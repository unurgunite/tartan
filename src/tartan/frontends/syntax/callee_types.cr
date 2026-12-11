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
      class CalleeTypes
        # Rounds are cheap and a file that still moves after five of them is a
        # case where the old answer (a premise) is the safe one.
        ROUNDS = 5

        def self.resolve(
          defs : Array(Tuple(DefNode, String?)),
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
          untyped_params : Bool,
          declarations : Contracts::Declarations::Set?,
          constants : Hash(String, IR::Type),
        ) : CalleeTypes
          types = new
          ROUNDS.times do
            learned = types.round(defs, table, file, contracts, provider, untyped_params, declarations, constants)
            break unless learned
          end
          types
        end

        @types = Hash(String, IR::Type).new

        # `name/arity/kind`: two methods of one name take different arguments,
        # and `def label` and `def self.label` are different methods.
        def lookup(name : String, arity : Int32, class_method : Bool) : IR::Type?
          @types["#{name}/#{arity}/#{class_method}"]?
        end

        def size : Int32
          @types.size
        end

        # One pass over every def, keeping the widest type seen for a name and
        # arity.  Returns whether anything changed.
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

        # Every answer this pass can give, grouped by name and arity.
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
            type = type_of(node, owner, table, file, contracts, provider, untyped_params, declarations, constants)
            next unless type
            (learned["#{node.name}/#{node.params.size}/#{node.class_method?}"] ||= [] of IR::Type) << type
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
      end
    end
  end
end
