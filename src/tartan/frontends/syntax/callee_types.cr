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

        # A mixin chain deeper than this is not worth following.
        BOUNDS = 8

        # The modules a class mixes in. `include` adds instance methods and
        # `extend` adds class methods; `prepend` adds instance methods that come
        # before the class's own, so a class does not fall back to them.
        record Edges, includes : Array(String), extends : Array(String), prepends : Array(String) do
          def self.none : Edges
            new([] of String, [] of String, [] of String)
          end

          def modules(class_method : Bool) : Array(String)
            class_method ? extends : includes
          end

          def mixes?(class_method : Bool) : Bool
            !modules(class_method).empty?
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
          aliases : Hash(String, String) = {} of String => String,
        ) : CalleeTypes
          types = new(mixed_in(tree), declared_accessors(tree), aliases, definitions_of(defs))
          ROUNDS.times do
            learned = types.round(defs, table, file, contracts, provider, untyped_params, declarations, constants)
            break unless learned
          end
          types.compute_raising(table, file, contracts, provider, untyped_params, declarations, constants)
          types
        end

        # One translated body, kept for the pass that finds methods that never
        # return normally.  A body with a cutoff still has the shape needed:
        # whether every path raises does not depend on its return type.
        record MethodBody, expr : IR::Expr, owner : String?, class_method : Bool

        @types = Hash(String, IR::Type).new
        @defined = Set(String).new
        @edges = Hash(String, Edges).new
        @prepended = Set(String).new
        @accessors = Hash(String, Array(String)).new
        @ivars = Hash(String, IR::Type).new
        # Every name the file defines a body for, whatever its arity: a `def`
        # replaces the name, so it also takes back a name an alias had.
        @names = Set(String).new
        # Instance-variable types read off `initialize`.  A reader in a later
        # method needs the type the constructor gave the field, not the type of
        # a write in that method's own body.
        @class_ivars = Hash(String, IR::Type).new
        # `alias new old`: `<owner>/<name>/<class_method>` to the name the body
        # lives under.  No arity, because an alias copies the target's parameter
        # list and the caller knows the arity it calls with.
        @aliases = Hash(String, String).new
        # Every name the file gives a body, by owner: a prepended module only
        # takes a call away from the class when it defines that name itself.
        @definitions = Hash(String, Set(String)).new
        # The translated bodies of this file, keyed like the type map, and the
        # methods whose body never returns normally.
        @bodies = Hash(String, MethodBody).new
        @raising = Set(String).new

        # `attr_reader :name` is a method the tree does not contain, so the type
        # of the instance variable it reads is the best answer there is. The name
        # keys are `<owner>/<name>/<arity>/<class_method>`, like the method map.
        def initialize(
          edges : Hash(String, Edges) = {} of String => Edges,
          accessors : Hash(String, Array(String)) = {} of String => Array(String),
          aliases : Hash(String, String) = {} of String => String,
          definitions : Hash(String, Set(String)) = {} of String => Set(String),
        )
          @edges = closure(edges)
          @accessors = accessors
          @aliases = aliases
          @definitions = definitions
          inherit_accessors
          @prepended = edges.keys.select { |owner| !(edges[owner]?.try(&.prepends) || [] of String).empty? }.to_set
        end

        # Follows mixins to their own mixins, so a class that includes a module
        # which itself includes another still finds the method. Ruby stops at the
        # first definition along the chain, so the modules are kept in the order
        # they are reached and the chain is walked, not unioned.
        private def closure(edges : Hash(String, Edges)) : Hash(String, Edges)
          BOUNDS.times do
            changed = false
            edges.each do |owner, edge|
              includes = edge.includes.flat_map { |mod| edges[mod]?.try(&.includes) || [] of String }
              extends = edge.extends.flat_map { |mod| edges[mod]?.try(&.includes) || [] of String }
              next if (includes - edge.includes).empty? && (extends - edge.extends).empty?
              edges[owner] = Edges.new(
                (edge.includes + includes).uniq!,
                (edge.extends + extends).uniq!,
                edge.prepends,
              )
              changed = true
            end
            break unless changed
          end
          edges
        end

        # The type of a call, when the file can answer it.
        #
        # The class's own method wins, because that is what Ruby does. Only when
        # the class has nothing of that name does a mixed-in module get a say,
        # and then the first module in the chain that defines it answers: the
        # chain is in `include` order, which is the order Ruby searches.
        def lookup(owner : String?, name : String, arity : Int32, class_method : Bool) : IR::Type?
          lookup(owner, name, arity, class_method, Set(String).new)
        end

        # Whether a call to this same-file method never returns normally: its
        # body ends in `raise`/`fail` or in a call to another such method.  An
        # unknown external method, or one that can return, is false.
        def raises?(owner : String?, name : String, arity : Int32, class_method : Bool) : Bool
          raises?(owner, name, arity, class_method, Set(String).new)
        end

        private def raises?(
          owner : String?,
          name : String,
          arity : Int32,
          class_method : Bool,
          seen : Set(String),
        ) : Bool
          return false if prepended?(owner) && prepended_definition?(owner, name, arity)
          exact = key(owner, name, arity, class_method)
          return true if @raising.includes?(exact)
          alias_key = key(owner, name, class_method)
          return aliased_raises?(owner, name, arity, class_method, seen) if @aliases.has_key?(alias_key)
          return false if @defined.includes?(exact)
          modules_of(owner, class_method).each do |mod|
            mixed = key(mod, name, arity, false)
            return true if @raising.includes?(mixed)
            return false if @defined.includes?(mixed)
          end
          false
        end

        private def aliased_raises?(
          owner : String?,
          name : String,
          arity : Int32,
          class_method : Bool,
          seen : Set(String),
        ) : Bool
          alias_key = key(owner, name, class_method)
          return false if @names.includes?(alias_key)
          target = @aliases[alias_key]?
          return false unless target && seen.add?(alias_key)
          raises?(owner, target, arity, class_method, seen)
        end

        private def lookup(
          owner : String?,
          name : String,
          arity : Int32,
          class_method : Bool,
          seen : Set(String),
        ) : IR::Type?
          exact = key(owner, name, arity, class_method)
          found = @types[exact]? || accessor(exact)
          # A prepended module sits ahead of the class's own methods, so when one
          # of them defines this name the file cannot say which method a call
          # reaches, and guessing the class's own type would name a method Ruby
          # does not call.  When no prepended module defines the name, the class
          # is the only answer there is.
          return if prepended?(owner) && prepended_definition?(owner, name, arity)
          return found if found
          alias_key = key(owner, name, class_method)
          return aliased(owner, name, arity, class_method, seen) if @aliases.has_key?(alias_key)
          # The owner defines the method but its body taught nothing, so the
          # answer is unknown.  Falling back to a module here would report the
          # module's type for a method the class overrides.
          return if @defined.includes?(exact)
          # A module's own `def` is an instance method of the module whichever
          # way it was mixed in: `include` lends it to instances and `extend`
          # lends it to the class, so the module side of the key is always an
          # instance method.
          modules_of(owner, class_method).each do |mod|
            mixed = key(mod, name, arity, false)
            found = @types[mixed]? || accessor(mixed)
            return found if found
            # The module defines the name but taught nothing, so the chain stops
            # here exactly as Ruby's lookup would.
            return if @defined.includes?(mixed)
          end
          nil
        end

        def size : Int32
          @types.size
        end

        # The name an alias finally stands for, or nil when the name is not an
        # alias.  Following the chain here lets the declared signatures answer
        # for an alias too: a contract is written against a name, and the target
        # is the name the body is proved under.
        def resolve_alias(owner : String?, name : String, class_method : Bool) : String?
          current = name
          BOUNDS.times do
            target = @aliases[key(owner, current, class_method)]?
            return current == name ? nil : current unless target
            current = target
          end
          current == name ? nil : current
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
          before = {@class_ivars.dup, @untyped_ivars.dup, @initialized_ivars.dup}
          learned = collect(defs, table, file, contracts, provider, untyped_params, declarations, constants)
          changed = tables_moved?(before)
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
            type = learn_def(node, owner, table, file, contracts, provider, untyped_params, declarations, constants)
            next unless type
            (learned[key(owner, node.name, node.params.size, node.class_method?)] ||= [] of IR::Type) << type
          end
          learned
        end

        # Registers the def and returns the type its body produces, if any.
        private def learn_def(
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
          @defined << key(owner, node.name, node.params.size, node.class_method?)
          @names << key(owner, node.name, node.class_method?)
          learn_ivars(owner, node, declarations)
          learn_class_ivars(owner, node, declarations)
          learn_setter(owner, node, declarations)
          type_of(node, owner, table, file, contracts, provider, untyped_params, declarations, constants)
        end

        # The constructor runs before anything else, so its literal writes seed
        # the class-wide table before the first round.  Writes in other methods
        # join it as each body is translated once the constructor establishes
        # the field, which keeps the answer independent of definition order.
        private def learn_class_ivars(owner : String?, node : DefNode, declarations : Contracts::Declarations::Set?) : Nil
          return unless owner && node.name == "initialize"
          learned = {} of String => IR::Type
          ivars_of(node.body, owner, learned, declared_params(owner, node, declarations))
          learned.each do |key, type|
            @initialized_ivars << key
            current = @class_ivars[key]?
            @class_ivars[key] = current.nil? ? type : IR::Type::Union.new([current, type]).normalize
          end
        end

        # A setter with a declared parameter type gives its attribute that type:
        # `def name=(value : String)` writes `@name`, and an `attr_reader :name`
        # can then answer even though the body is not a literal assignment.
        private def learn_setter(owner : String?, node : DefNode, declarations : Contracts::Declarations::Set?) : Nil
          return unless owner
          return unless node.name.match(/\A[A-Za-z_]\w*=\z/)
          type = node.params.first?.try(&.type)
          unless type
            signature = declarations.try(&.lookup(owner, node.name, node.class_method?))
            type = signature.try(&.params.first?).try(&.type) if signature.try(&.bindable?)
          end
          name = "@#{node.name.rchop('=')}"
          unless type
            @untyped_ivars << ivar_key(owner, name)
            return
          end
          remember_ivar(owner, name, type.normalize)
          remember_ivar(owner, name, type.normalize, @class_ivars)
        end

        # What the tree says an instance variable holds, which is enough to
        # answer an `attr_reader` when every assignment agrees.
        private def learn_ivars(owner : String?, node : DefNode, declarations : Contracts::Declarations::Set?) : Nil
          scope = owner
          return unless scope
          ivars_of(node.body, scope, nil, declared_params(owner, node, declarations))
        end

        # The types a definition's parameters carry: the annotation the adapter
        # kept, or the declaration for the same method.  A write of such a
        # parameter is typed, so the field it lands in is known rather than
        # unknown.
        private def declared_params(
          owner : String?,
          node : DefNode,
          declarations : Contracts::Declarations::Set?,
        ) : Hash(String, IR::Type)
          types = {} of String => IR::Type
          node.params.each do |param|
            type = param.type
            types[param.name] = type.normalize if type
          end
          return types unless owner
          signature = declarations.try(&.lookup(owner, node.name, node.class_method?))
          return types unless signature.try(&.bindable?)
          signature.try(&.params).try &.each do |param|
            types[param.name] = param.type.normalize unless types.has_key?(param.name)
          end
          types
        end

        # A literal and a constructed object are read, because both carry their
        # own type.  A value built by any other call would need the call's type,
        # and answering an accessor with a guess is worse than leaving the call
        # a cutoff.
        private def ivars_of(
          node : Node?,
          owner : String,
          table : Hash(String, IR::Type)? = nil,
          params : Hash(String, IR::Type) = {} of String => IR::Type,
        ) : Nil
          target = table || @ivars
          case node
          when Nil           then nil
          when IvarWriteNode then assigned_ivar(node, owner, target, params)
          when CallNode      then setter_of(node, owner, target, params)
          when SeqNode       then node.nodes.each { |child| ivars_of(child, owner, target, params) }
          when IfNode        then branches_of(node, owner, target, params)
          when CaseNode      then node.whens.each { |arm| ivars_of(arm.body, owner, target, params) }
          when RescueNode    then nested_of([node.body, node.rescue_body], owner, target, params)
          when BlockNode     then ivars_of(node.body, owner, target, params)
          end
        end

        private def assigned_ivar(
          node : IvarWriteNode,
          owner : String,
          table : Hash(String, IR::Type),
          params : Hash(String, IR::Type) = {} of String => IR::Type,
        ) : Nil
          case value = node.value
          when LitNode
            remember_ivar(owner, node.name, IR::Literal.new(value.value).static_type.normalize, table)
          when ConstructNode
            remember_ivar(owner, node.name, value.type.normalize, table)
          when VarNode
            if type = params[value.name]?
              remember_ivar(owner, node.name, type.normalize, table)
            else
              @untyped_ivars << ivar_key(owner, node.name)
            end
          end
        end

        # `self.x = v` writes `@x` through the attribute's setter.  The value's
        # type is known when the write is literal or a constructed object;
        # anything else leaves the field unknown, which is not the same as `nil`.
        private def setter_of(
          node : CallNode,
          owner : String,
          table : Hash(String, IR::Type),
          params : Hash(String, IR::Type) = {} of String => IR::Type,
        ) : Nil
          return unless node.receiver.is_a?(SelfNode)
          return unless node.name.matches?(/\A[A-Za-z_]\w*=\z/) && node.args.size == 1
          name = "@#{node.name.rchop('=')}"
          case value = node.args.first
          when LitNode       then remember_ivar(owner, name, IR::Literal.new(value.value).static_type.normalize, table)
          when ConstructNode then remember_ivar(owner, name, value.type.normalize, table)
          when VarNode
            if type = params[value.name]?
              remember_ivar(owner, name, type.normalize, table)
            else
              @untyped_ivars << ivar_key(owner, name)
            end
          else
            @untyped_ivars << ivar_key(owner, name)
          end
        end

        private def branches_of(
          node : IfNode,
          owner : String,
          table : Hash(String, IR::Type),
          params : Hash(String, IR::Type),
        ) : Nil
          nested_of([node.then_node, node.else_node].compact, owner, table, params)
        end

        private def nested_of(
          nodes : Array(Node),
          owner : String,
          table : Hash(String, IR::Type),
          params : Hash(String, IR::Type),
        ) : Nil
          nodes.each { |child| ivars_of(child, owner, table, params) }
        end

        # Keyed by the class, not by the method that assigns it: `initialize`
        # sets `@name` and `show` reads it through the reader.
        # The adapter keeps the `@` in the name, so the key drops it and
        # `attr_reader :name` can look it up by the attribute's own name.
        private def remember_ivar(
          owner : String,
          name : String,
          type : IR::Type,
          table : Hash(String, IR::Type) = @ivars,
        ) : Nil
          stored = "#{owner}/@#{name.lchop('@')}"
          current = table[stored]?
          table[stored] = current.nil? ? type : IR::Type::Union.new([current, type]).normalize
        end

        # The class-wide field types, keyed like the accessor table.
        getter class_ivars : Hash(String, IR::Type)

        # Fields the class writes with a value nobody typed.  A read in another
        # method cannot claim a type for such a field: what is stored there is
        # whatever the writer passed, so the read is unknown rather than `nil`.
        getter untyped_ivars = Set(String).new

        # Fields the constructor establishes.  A field it never sets is `nil`
        # before its first write at runtime, so another method's write alone
        # cannot type reads of it.
        getter initialized_ivars = Set(String).new

        # Whether a round learned a field type, which is as much a fact for the
        # next round as a method type is.
        private def tables_moved?(before : Tuple(Hash(String, IR::Type), Set(String), Set(String))) : Bool
          @class_ivars != before[0] || @untyped_ivars != before[1] || @initialized_ivars != before[2]
        end

        private def ivar_key(owner : String, name : String) : String
          "#{owner}/@#{name.lchop('@')}"
        end

        # A translated body knows the types it gave each instance variable,
        # including a `self.x = v` setter write.  The constructor establishes
        # which fields exist; writes elsewhere join the class-wide table only
        # for those fields, because an unset field reads `nil` before its first
        # write at runtime.
        private def harvest_ivars(owner : String?, ivars : Hash(String, IR::Type), constructor : Bool) : Nil
          return unless owner
          ivars.each do |name, type|
            key = ivar_key(owner, name)
            if constructor
              @initialized_ivars << key
            elsif !@initialized_ivars.includes?(key)
              next
            end
            if type.normalize.is_a?(IR::Type::Top)
              @untyped_ivars << key
              next
            end
            remember_ivar(owner, name, type.normalize, @class_ivars)
          end
        end

        # An alias is a method of this class under another name, so it wins over
        # a mixed-in module exactly as a `def` would.  The guard stops an alias
        # chain that loops back on itself.
        private def aliased(
          owner : String?,
          name : String,
          arity : Int32,
          class_method : Bool,
          seen : Set(String),
        ) : IR::Type?
          alias_key = key(owner, name, class_method)
          # A `def` of the name takes it back.  Ruby copies the target's body
          # into the alias when the alias is made, so a later definition of the
          # name replaces it however many parameters it takes.
          return if @names.includes?(alias_key)
          target = @aliases[alias_key]?
          return unless target && seen.add?(alias_key)
          lookup(owner, target, arity, class_method, seen)
        end

        private def key(owner : String?, name : String, arity : Int32, class_method : Bool) : String
          "#{owner}/#{name}/#{arity}/#{class_method}"
        end

        # The alias key leaves out the arity: an alias copies the target's
        # parameter list, so the arity belongs to the call, not to the name.
        private def key(owner : String?, name : String, class_method : Bool) : String
          "#{owner}/#{name}/#{class_method}"
        end

        # Marks same-file methods whose body never returns normally: every path
        # ends in `raise`/`fail` or a call to another such method.  The loop
        # repeats until no method is added, so helper chains converge and a
        # recursive cycle stays unmarked because it proves nothing.
        def compute_raising(
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
          untyped_params : Bool,
          declarations : Contracts::Declarations::Set?,
          constants : Hash(String, IR::Type),
        ) : Nil
          return if @bodies.empty?
          translator = wired_translator(table, file, contracts, provider, untyped_params, declarations, constants)
          loop do
            changed = false
            @bodies.each do |method_key, body|
              next if @raising.includes?(method_key)
              next unless translator.never_returns?(body.expr, body.owner, body.class_method)
              @raising << method_key
              changed = true
            end
            break unless changed
          end
        end

        # The same class-wide ivar tables the final translation uses, so a read
        # during this pass sees the writes harvested by earlier methods.
        private def wired_translator(
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
          untyped_params : Bool,
          declarations : Contracts::Declarations::Set?,
          constants : Hash(String, IR::Type),
        ) : Translator
          translator = Translator.new(table, file, contracts, provider, untyped_params, declarations, constants)
          translator.callee_types = self
          translator.class_ivars = @class_ivars
          translator.untyped_ivars = @untyped_ivars
          translator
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
          translator = wired_translator(table, file, contracts, provider, untyped_params, declarations, constants)
          method = translator.translate(node, owner)
          remember_body(node, owner, method.body)
          harvest_ivars(owner, translator.ivars, node.name == "initialize")
          return unless translator.cutoffs.empty? && method.hypotheses.empty?
          type = method.body.static_type.normalize
          # `Top` says nothing, so recording it would answer a later call with a
          # type that is not one.  The call keeps its premise instead.
          return if type.is_a?(IR::Type::Top)
          type
        rescue Unsupported | InternalError
          nil
        end

        private def remember_body(node : DefNode, owner : String?, body : IR::Expr) : Nil
          @bodies[key(owner, node.name, node.params.size, node.class_method?)] = MethodBody.new(body, owner, node.class_method?)
        end

        # An accessor is answered from the instance variable when its class
        # declares it and every literal assignment to that variable agrees.
        private def accessor(exact : String) : IR::Type?
          owner, name = split_method_key(exact)
          names = @accessors[owner]?
          return unless names.try(&.includes?(name))
          key = "#{owner}/@#{name.lchop('@')}"
          return if @untyped_ivars.includes?(key)
          @ivars[key]?
        end

        private def split_method_key(exact : String) : Tuple(String, String)
          parts = exact.split('/')
          {parts[0], parts[1]}
        end

        # A module or another class declaring an accessor lends it, so a class
        # that includes helpers keeps the names it got.
        private def inherit_accessors : Nil
          @edges.each do |owner, edges|
            borrowed = edges.includes.compact_map { |mod| @accessors[mod]? }.flatten
            next if borrowed.empty?
            @accessors[owner] = ((@accessors[owner]? || [] of String) + borrowed).uniq!
          end
        end

        # Whether a module the owner prepends defines this method, following the
        # prepends of those modules the way the closure follows includes.  The
        # answer comes from the file, not from what a pass has learned so far, so
        # it does not change between rounds.
        private def prepended_definition?(owner : String?, name : String, arity : Int32) : Bool
          return false unless owner
          frontier = @edges[owner]?.try(&.prepends) || [] of String
          seen = Set(String).new
          BOUNDS.times do
            fresh = frontier.select { |mod| seen.add?(mod) }
            break if fresh.empty?
            return true if fresh.any? { |mod| defined_there?(mod, name, arity) }
            frontier = fresh.flat_map { |mod| @edges[mod]?.try(&.prepends) || [] of String }
          end
          false
        end

        private def defined_there?(owner : String, name : String, arity : Int32) : Bool
          @definitions[owner]?.try(&.includes?("#{name}/#{arity}")) || false
        end

        # The names every owner gives a body, keyed `<name>/<arity>`, read once
        # from the tree so a prepended module is known before the passes start.
        private def self.definitions_of(defs : Array(Tuple(DefNode, String?))) : Hash(String, Set(String))
          found = Hash(String, Set(String)).new
          defs.each do |node, owner|
            next unless owner
            (found[owner] ||= Set(String).new) << "#{node.name}/#{node.params.size}"
          end
          found
        end

        private def prepended?(owner : String?) : Bool
          return false unless owner
          @prepended.includes?(owner)
        end

        private def modules_of(owner : String?, class_method : Bool) : Array(String)
          scope = owner
          return [] of String unless scope
          @edges[scope]?.try(&.modules(class_method)) || [] of String
        end

        # `include M` and `extend M` inside a class or module body.
        # `attr_reader :name` and friends declare a method the tree does not
        # contain; the reader names are kept per class so an accessor call can be
        # answered from the variable.
        # A mixin named by a path is a module the file may define; a bare name is
        # looked up from the top as well as from the enclosing scope.
        private def self.mixed_modules(node : CallNode) : Array(String)
          node.args.compact_map do |arg|
            case arg
            when ConstantReadNode then arg.name
            when ConstantPathNode then arg.path
            end
          end
        end

        private def self.declared_accessors(tree : Node) : Hash(String, Array(String))
          found = Hash(String, Array(String)).new
          collect_accessors(tree, found, nil)
          found
        end

        private def self.collect_accessors(node : Node?, found : Hash(String, Array(String)), owner : String?) : Nil
          case node
          when Nil
            nil
          when ModuleNode, ClassNode
            collect_accessors(node.body, found, owner ? "#{owner}::#{node.name}" : node.name)
          when SeqNode
            node.nodes.each { |child| collect_accessors(child, found, owner) }
          when CallNode
            declare_accessor(node, found, owner)
          end
        end

        # `attr_reader :name` makes a method named after the variable; the writer
        # and the predicate read the same variable, so they are listed too.
        private def self.declare_accessor(node : CallNode, found : Hash(String, Array(String)), owner : String?) : Nil
          return unless owner
          return unless node.receiver.nil?
          readers = READERS[node.name]?
          return unless readers
          names = node.args.compact_map(&.as?(LitNode)).compact_map { |arg| attribute_name(arg.value) }
          return if names.empty?
          methods = names.flat_map { |name| readers.map { |form| form % name } }
          (found[owner] ||= [] of String).concat(methods)
        end

        # Which methods each declaration creates. `attr` makes both a reader and a
        # writer; the writer returns what was assigned, so it is not a reader.
        READERS = {
          "attr_reader"   => ["%s"],
          "attr_writer"   => [] of String,
          "attr_accessor" => ["%s"],
          "attr"          => ["%s"],
        }

        MIXINS = ["include", "extend", "prepend"]

        # `attr_reader :name` passes a symbol; `attr_reader "name"` a string.
        private def self.attribute_name(value : IR::LiteralValue) : String?
          case value
          when String            then value
          when IR::SymbolLiteral then value.name
          when Symbol            then value.to_s
          end
        end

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
            name = qualify(owner, node.name)
            collect_edges(node.body, found, name)
          when SeqNode
            node.nodes.each { |child| collect_edges(child, found, owner) }
          when CallNode
            edge(node, found, owner)
          end
        end

        # A type defined inside another type is named by the path from the top,
        # which is how the file names it too: `Deep::Inner` is `Deep::Inner`.
        private def self.qualify(owner : String?, name : String) : String
          return name if name.includes?("::") || owner.nil?
          "#{owner}::#{name}"
        end

        # Only a bare constant argument names a module the file can follow;
        # `include A::B` stays unknown, which costs the call rather than guessing.
        private def self.edge(node : CallNode, found : Hash(String, Edges), owner : String?) : Nil
          return unless owner
          return unless node.receiver.nil?
          return unless MIXINS.includes?(node.name)
          modules = mixed_modules(node)
          return if modules.empty?
          current = found[owner]? || Edges.none
          found[owner] = case node.name
                         when "include"
                           Edges.new((current.includes + modules).uniq!, current.extends, current.prepends)
                         when "extend"
                           Edges.new(current.includes, (current.extends + modules).uniq!, current.prepends)
                         else
                           Edges.new(current.includes, current.extends, (current.prepends + modules).uniq!)
                         end
        end
      end
    end
  end
end
