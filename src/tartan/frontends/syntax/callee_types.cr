require "../../ir"
require "./nodes"
require "./symbol_table"
require "./translator"

module Tartan
  module Frontends
    module Syntax
      # The types of the methods defined in the same file, read off their bodies.
      #
      # A call into the same file has a type, and it is a fact about the code
      # rather than a promise: typing the callee's body answers it. The answer
      # depends on other answers (a body may call another method whose type is
      # not known yet), so the passes repeat until a round learns nothing new.
      # Mutual recursion never makes progress and stays unknown, which is the
      # honest answer for it.
      #
      # A body that needs a premise or hits a cutoff teaches nothing. Taking its
      # type anyway would carry that assumption into every caller as a fact,
      # which is what ADR 0002 forbids, so such a method is left out of the map.
      #
      # A call is answered per class, not per file: two classes that both define
      # `value` are two different methods. A class that mixes a module in is the
      # exception, because there the method really does come from the module.
      class CalleeTypes
        # Rounds are cheap and a file that still moves after five of them is a
        # case where the old answer (a premise) is the safe one.
        ROUNDS = 5

        # The modules a class mixes in. `include` adds instance methods and
        # `extend` adds class methods; both are recorded by name.
        record Edges, includes : Array(String), extends : Array(String) do
          def self.none : Edges
            new([] of String, [] of String)
          end

          def modules(class_method : Bool) : Array(String)
            class_method ? extends : includes
          end
        end

        def self.resolve(
          tree : Node,
          defs : Array(Tuple(DefNode, String?)),
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
          untyped_params : Bool,
          declarations : Contracts::Declarations::Set?,
          constants : Hash(String, IR::Type),
        ) : CalleeTypes
          types = new(mixed_in(tree))
          ROUNDS.times do
            learned = types.round(defs, table, file, contracts, provider, untyped_params, declarations, constants)
            break unless learned
          end
          types
        end

        @types = Hash(String, IR::Type).new
        @defined = Set(String).new

        def initialize(@edges : Hash(String, Edges) = {} of String => Edges)
        end

        # The type of a call, when the file can answer it.
        #
        # The class's own method wins, because that is what Ruby does. Only when
        # the class has nothing of that name does an included (or extended)
        # module get a say, and then the answer is the union of every module that
        # defines it, since which one wins depends on include order.
        def lookup(owner : String?, name : String, arity : Int32, class_method : Bool) : IR::Type?
          exact = key(owner, name, arity, class_method)
          found = @types[exact]?
          return found if found
          # The owner defines the method but its body taught nothing, so the
          # answer is unknown.  Falling back to a module here would report the
          # module's type for a method the class overrides.
          return if @defined.includes?(exact)
          # A module's own `def` is an instance method of the module whichever
          # way it was mixed in: `include` lends it to instances and `extend`
          # lends it to the class, so the module side of the key is always an
          # instance method.
          candidates = modules_of(owner, class_method).compact_map { |mod| @types[key(mod, name, arity, false)]? }
          return if candidates.empty?
          IR::Type::Union.new(candidates).normalize
        end

        def size : Int32
          @types.size
        end

        # One pass over every def, keeping the widest type seen for a method.
        # Returns whether anything changed.
        def round(
          defs : Array(Tuple(DefNode, String?)),
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
          untyped_params : Bool,
          declarations : Contracts::Declarations::Set?,
          constants : Hash(String, IR::Type),
        ) : Bool
          learned = collect(defs, table, file, contracts, provider, untyped_params, declarations, constants)
          changed = false
          learned.each do |key, types|
            type = IR::Type::Union.new(types).normalize
            next if @types[key]? == type
            @types[key] = type
            changed = true
          end
          changed
        end

        # Every answer this pass can give, grouped by method.
        private def collect(
          defs : Array(Tuple(DefNode, String?)),
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
          untyped_params : Bool,
          declarations : Contracts::Declarations::Set?,
          constants : Hash(String, IR::Type),
        ) : Hash(String, Array(IR::Type))
          learned = Hash(String, Array(IR::Type)).new
          defs.each do |node, owner|
            key = key(owner, node.name, node.params.size, node.class_method?)
            @defined << key
            type = type_of(node, owner, table, file, contracts, provider, untyped_params, declarations, constants)
            next unless type
            (learned[key] ||= [] of IR::Type) << type
          end
          learned
        end

        # The type of one body, or nil when the body cannot answer on its own.
        private def type_of(
          node : DefNode,
          owner : String?,
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
          untyped_params : Bool,
          declarations : Contracts::Declarations::Set?,
          constants : Hash(String, IR::Type),
        ) : IR::Type?
          translator = Translator.new(table, file, contracts, provider, untyped_params, declarations, constants)
          translator.callee_types = self
          method = translator.translate(node, owner)
          return unless translator.cutoffs.empty? && method.hypotheses.empty?
          type = method.body.static_type.normalize
          # `Top` says nothing, so recording it would answer a later call with a
          # type that is not one.  The call keeps its premise instead.
          return if type.is_a?(IR::Type::Top)
          type
        rescue Unsupported | InternalError
          nil
        end

        private def key(owner : String?, name : String, arity : Int32, class_method : Bool) : String
          "#{owner}/#{name}/#{arity}/#{class_method}"
        end

        private def modules_of(owner : String?, class_method : Bool) : Array(String)
          return [] of String unless owner
          @edges[owner]?.try(&.modules(class_method)) || [] of String
        end

        # `include M` and `extend M` inside a class or module body.
        private def self.mixed_in(tree : Node) : Hash(String, Edges)
          found = Hash(String, Edges).new
          collect_edges(tree, found, nil)
          found
        end

        private def self.collect_edges(node : Node?, found : Hash(String, Edges), owner : String?) : Nil
          case node
          when Nil
            nil
          when ModuleNode, ClassNode
            name = owner ? "#{owner}::#{node.name}" : node.name
            collect_edges(node.body, found, name)
          when SeqNode
            node.nodes.each { |child| collect_edges(child, found, owner) }
          when CallNode
            edge(node, found, owner)
          end
        end

        # Only a bare constant argument names a module the file can follow;
        # `include A::B` stays unknown, which costs the call rather than guessing.
        private def self.edge(node : CallNode, found : Hash(String, Edges), owner : String?) : Nil
          return unless owner
          return unless node.receiver.nil?
          mixed = node.name == "include"
          return unless mixed || node.name == "extend"
          modules = node.args.compact_map { |arg| arg.as?(ConstantReadNode).try(&.name) }
          return if modules.empty?
          current = found[owner]? || Edges.none
          found[owner] = if mixed
                           Edges.new((current.includes + modules).uniq!, current.extends)
                         else
                           Edges.new(current.includes, (current.extends + modules).uniq!)
                         end
        end
      end
    end
  end
end
