require "../../ir"
require "../../contracts"
require "../../premises"

require "./unsupported"
require "./nodes"
require "./call_site"
require "./symbol_table"
require "./translator"
require "./callee_types"

module Tartan
  module Frontends
    module Syntax
      # The outcome of translating one file.
      #
      # A cutoff belongs to one method, so a single unsupported construct costs
      # that method rather than the file.  Constructs outside any method (an
      # `include`, a `lib` block) are reported in `file_cutoffs`.
      struct Result
        getter methods : Array(IR::Method)
        getter cutoffs : Array(IR::CutoffEvent)
        getter file_cutoffs : Array(IR::CutoffEvent)
        getter contracted_methods : Int32
        # Every def in scope, whether it became a method or a cutoff.
        getter defs : Int32
        # Imported signatures this file did not use.  A declarations document
        # may describe several files, so these are a warning, not an error.
        getter unused_declarations : Array(Contracts::Declarations::Signature)
        # Signatures whose owner is defined in this file but whose method is
        # not, and signatures this file's methods declined.
        getter missing_declarations : Array(Contracts::Declarations::Signature)
        getter declined_declarations : Array(Contracts::Declarations::Signature)
        getter declaration_usage : Contracts::Declarations::Usage?
        # Open premises with the type behind them, ready to be checked against a
        # running program.
        getter premises : Array(Premises::Premise)
        # Non-fatal contradictions noticed while translating, such as a
        # declaration whose promised return type the body cannot produce.
        getter warnings : Array(String)
        # Call expressions with the types inferred at each site.
        getter call_sites : Array(CallSite)

        def initialize(
          @methods : Array(IR::Method),
          @cutoffs : Array(IR::CutoffEvent),
          @file_cutoffs : Array(IR::CutoffEvent),
          @contracted_methods : Int32,
          @defs : Int32,
          @unused_declarations : Array(Contracts::Declarations::Signature) = [] of Contracts::Declarations::Signature,
          @premises : Array(Premises::Premise) = [] of Premises::Premise,
          @warnings : Array(String) = [] of String,
          @missing_declarations : Array(Contracts::Declarations::Signature) = [] of Contracts::Declarations::Signature,
          @declined_declarations : Array(Contracts::Declarations::Signature) = [] of Contracts::Declarations::Signature,
          @declaration_usage : Contracts::Declarations::Usage? = nil,
          @call_sites : Array(CallSite) = [] of CallSite,
        )
        end
      end

      # Walks a neutral tree and produces IR.
      #
      # Every language shares this walk; an adapter only supplies the tree, so
      # a new frontend is a parser and a node mapping, not a second translator.
      module Frontend
        extend self

        # The defs, owners and generated method names found in one tree.
        private class Definitions
          getter defs = [] of Tuple(DefNode, String?)
          getter cutoffs = [] of IR::CutoffEvent
          getter owners = Set(String).new
          getter method_keys = Set(String).new
          getter def_keys = Set(String).new
        end

        # Everything one file's translation shares: the tables built from the
        # tree, the settings every def is translated under, and the cutoffs that
        # belong to the file rather than to a method.
        private struct Context
          getter file : String
          getter table : SymbolTable
          getter defs : Array(Tuple(DefNode, String?))
          getter file_cutoffs : Array(IR::CutoffEvent)
          getter constants : Hash(String, IR::Type)
          getter callees : CalleeTypes
          getter contracts : Contracts::Registry
          getter provider : String
          getter? untyped_params : Bool
          getter declarations : Contracts::Declarations::Set?
          getter global_aliases : Hash(String, String)
          getter class_constants : Set(String)
          getter globals : Hash(String, IR::Type)?
          getter owners : Set(String)
          getter method_keys : Set(String)
          getter def_keys : Set(String)
          getter exception_parents : Hash(String, String)

          def initialize(
            @file, @table, @defs, @file_cutoffs, @constants, @callees,
            @contracts, @provider, @untyped_params, @declarations, @global_aliases, @class_constants,
            @globals, @owners, @method_keys, @def_keys, @exception_parents,
          )
          end
        end

        # Symbol reported for a cutoff outside any method.
        FILE_SYMBOL = "<file>"

        def translate(
          tree : Node,
          file : String,
          contracts : Contracts::Registry = Contracts.default,
          provider : String = "crystal",
          untyped_params : Bool = false,
          declarations : Contracts::Declarations::Set? = nil,
          globals : Hash(String, IR::Type)? = nil, exception_parents : Hash(String, String) = {} of String => String,
        ) : Result
          context = build_context(tree, file, contracts, provider, untyped_params, declarations, globals, exception_parents)
          methods = [] of IR::Method
          cutoffs = [] of IR::CutoffEvent
          call_sites = [] of CallSite
          used = translate_defs(context, methods, cutoffs, call_sites)
          leftover = unused(declarations, used)
          missing, declined, usage = classify_declarations(leftover, context)
          Result.new(
            methods, cutoffs, context.file_cutoffs, contracted(context.defs), context.defs.size,
            leftover, premises(methods, context.constants), declaration_warnings(methods, declarations),
            missing, declined, usage, call_sites,
          )
        end

        # Builds the tables in dependency order: the symbol table first, then the
        # constants (an initializer may read another), then the callee types (a
        # body may call a method whose type comes from an initializer).
        private def build_context(
          tree : Node,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
          untyped_params : Bool,
          declarations : Contracts::Declarations::Set?,
          globals : Hash(String, IR::Type)?, extra_exception_parents : Hash(String, String),
        ) : Context
          table = SymbolTable.build(tree); scan = scan_definitions(tree)
          aliases, global_aliases = alias_maps(tree)
          aliases.each_key { |key| scan.method_keys << key }
          constants, class_constants = constant_types(tree, table, file, contracts, provider)
          callees = CalleeTypes.resolve(
            tree, scan.defs, table, file, contracts, provider, untyped_params, declarations, constants, aliases,
          )
          Context.new(
            file, table, scan.defs, scan.cutoffs, constants, callees, contracts, provider, untyped_params,
            declarations, global_aliases, class_constants, globals, scan.owners, scan.method_keys, scan.def_keys,
            exception_parents(tree, extra_exception_parents),
          )
        end

        # Class declarations in the file and the required files, so a rescue can
        # match a user-defined exception against its declared superclass.  The
        # current file's declarations win when both name the same class.
        def exception_parents(tree : Node, extra : Hash(String, String) = {} of String => String) : Hash(String, String)
          found = extra.dup
          collect_exception_parents(tree, found, nil)
          found
        end

        private def collect_exception_parents(node : Node?, found : Hash(String, String), owner : String?) : Nil
          case node
          when Nil, DefNode
            nil
          when ClassNode
            qualified = qualify(owner, node.name)
            if (parent = node.superclass) && !parent.empty?
              found[qualified] = parent
              found[node.name] ||= parent
            end
            collect_exception_parents(node.body, found, qualified)
          when ModuleNode
            collect_exception_parents(node.body, found, qualify(owner, node.name))
          when SeqNode
            node.nodes.each { |child| collect_exception_parents(child, found, owner) }
          end
        end

        # A declaration is a promise from outside, so it answers a call even
        # when the body says something else.  When the two are visibly disjoint
        # the reader should see the contradiction, not only the caller that
        # trusts the promise.
        private def declaration_warnings(
          methods : Array(IR::Method),
          declarations : Contracts::Declarations::Set?,
        ) : Array(String)
          return [] of String unless declarations
          warnings = methods.compact_map do |method|
            signature = declarations.lookup(method.owner, method.name, method.class_method?)
            next unless signature && signature.bindable?
            declared = signature.return_type.normalize
            inferred = method.body.static_type.normalize
            next unless IR::Type.refutable?(inferred, declared)
            reason = Contracts::DeclCheck.check(declared, inferred)
            suffix = reason ? " (#{reason})" : ""
            "declaration for #{signature.symbol} promises #{declared.to_lean}, the body yields #{inferred.to_lean}#{suffix}"
          end
          declarations.rejected.each do |symbol|
            warnings << "external signature #{symbol} was rejected: falling back to inferred types"
          end
          warnings
        end

        # The IR keeps the proposition but not the type it mentions, so the type
        # comes from the constant table the translator worked from.  The
        # proposition text is the only marker of which premise kind this is.
        private def premises(methods : Array(IR::Method), constants : Hash(String, IR::Type)) : Array(Premises::Premise)
          found = [] of Premises::Premise
          methods.each do |method|
            method.hypotheses.each do |hypothesis|
              next unless hypothesis.lean_prop.starts_with?("Tartan.ConstantValue")

              type = constants[hypothesis.symbol]?
              next unless type

              found << Premises::Premise.new(hypothesis.symbol, type, method.owner, method.symbol)
            end
          end
          found.uniq! { |premise| "#{premise.qualified}:#{premise.type_name}" }
          found
        end

        # Every signature a def was proved against, so the ones left over can
        # be reported.
        private def translate_defs(
          context : Context,
          methods : Array(IR::Method),
          cutoffs : Array(IR::CutoffEvent),
          call_sites : Array(CallSite),
        ) : Array(Contracts::Declarations::Signature)
          used = [] of Contracts::Declarations::Signature
          context.defs.each do |node, owner|
            signature = translate_def(context, node, owner, methods, cutoffs, call_sites)
            used << signature if signature
          end
          used
        end

        private def translate_def(
          context : Context,
          node : DefNode,
          owner : String?,
          methods : Array(IR::Method),
          cutoffs : Array(IR::CutoffEvent),
          call_sites : Array(CallSite),
        ) : Contracts::Declarations::Signature?
          translator = translator_for(context)
          methods << translator.translate(node, owner)
          call_sites.concat(translator.call_sites)
          cutoffs << translator.cutoffs.first unless translator.cutoffs.empty?
          translator.used_declaration
        rescue ex : Unsupported
          symbol = IR::Method.symbol_for(owner, node.name, node.class_method?)
          cutoffs << IR::CutoffEvent.new(ex.reason, symbol, ex.detail, ex.span || node.span)
          # The signature may have been read before the method became a cutoff.
          translator.try(&.used_declaration)
        rescue ex : InternalError
          # A translator bug costs the method it happened in, not the file: the
          # rest of the file still reaches the IR, and the report names the
          # method rather than aborting the run.
          symbol = IR::Method.symbol_for(owner, node.name, node.class_method?)
          cutoffs << IR::CutoffEvent.new(InternalError::REASON, symbol, "internal error: #{ex.detail}", ex.span || node.span)
          translator.try(&.used_declaration)
        end

        private def translator_for(context : Context) : Translator
          translator = Translator.new(
            context.table, context.file, context.contracts, context.provider,
            context.untyped_params?, context.declarations, context.constants,
          )
          translator.callee_types = context.callees
          translator.global_aliases = context.global_aliases
          translator.class_constants = context.class_constants
          translator.shared_globals = context.globals
          translator.class_ivars = context.callees.class_ivars
          translator.exception_parents = context.exception_parents
          translator.untyped_ivars = context.callees.untyped_ivars
          translator.class_names = context.owners
          translator
        end

        # A document may describe several files, so a signature this file did
        # not use is expected.  A signature it did use is no longer news.
        private def unused(
          declarations : Contracts::Declarations::Set?,
          used : Array(Contracts::Declarations::Signature),
        ) : Array(Contracts::Declarations::Signature)
          return [] of Contracts::Declarations::Signature unless declarations
          taken = used.map(&.canonical_json)
          declarations.signatures.reject { |signature| taken.includes?(signature.canonical_json) }
        end

        # Splits the leftovers into what belongs to this file and what belongs
        # to the rest of the project document.
        private def classify_declarations(
          leftover : Array(Contracts::Declarations::Signature),
          context : Context,
        ) : Tuple(
          Array(Contracts::Declarations::Signature),
          Array(Contracts::Declarations::Signature),
          Contracts::Declarations::Usage?,
        )
          return {leftover, [] of Contracts::Declarations::Signature, nil} unless context.declarations
          missing = leftover.select { |signature| declaration_missing?(signature, context) }
          declined = leftover.select { |signature| declaration_declined?(signature, context) }
          usage = Contracts::Declarations::Usage.new(
            leftover.size, missing.map(&.symbol), declined.map(&.symbol),
          )
          {missing, declined, usage}
        end

        private def declaration_missing?(signature : Contracts::Declarations::Signature, context : Context) : Bool
          owner = signature.owner
          return false unless owner && context.owners.includes?(owner)
          key = method_key(owner, signature.method, signature.class_method?)
          !context.method_keys.includes?(key)
        end

        private def declaration_declined?(signature : Contracts::Declarations::Signature, context : Context) : Bool
          return false if signature.bindable?
          key = method_key(signature.owner, signature.method, signature.class_method?)
          context.def_keys.includes?(key)
        end

        private def method_key(owner : String?, name : String, class_method : Bool) : String
          "#{owner}/#{name}/#{class_method}"
        end

        # The type of every constant the file assigns exactly once, keyed by
        # name.  Two assignments of one name say nothing stable, so the name is
        # left out and a read of it stays `Top`.
        #
        # An initializer may read another constant, so the names are typed in
        # dependency order: a name whose initializer reads a constant that is
        # not typed yet waits for the next pass.  A cycle never makes progress
        # and stays `Top`, which is the honest answer for it.
        private def constant_types(
          tree : Node,
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
        ) : Tuple(Hash(String, IR::Type), Set(String))
          writes = Hash(String, Array(Node)).new
          collect_constants(tree, writes)
          # `Hash.new` takes its capacity as a keyword, which CAT-038 does not see.
          # catalyst:disable CAT-038
          single = Hash(String, Node).new(initial_capacity: writes.size)
          writes.each { |name, values| single[name] = values.first if values.size == 1 }
          resolve_constants(single, table, file, contracts, provider)
        end

        private def resolve_constants(
          single : Hash(String, Node),
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
        ) : Tuple(Hash(String, IR::Type), Set(String))
          resolved = Hash(String, IR::Type).new
          class_constants = Set(String).new
          pending = single.keys
          loop do
            progressed = pending.any? do |name|
              resolve_constant(name, single, resolved, class_constants, table, file, contracts, provider)
            end
            pending = pending.reject { |name| resolved.has_key?(name) }
            break if pending.empty? || !progressed
          end
          {resolved, class_constants}
        end

        # Types one constant, unless its initializer reads a constant this file
        # assigns but has not resolved yet.  Returns whether it made progress.
        private def resolve_constant(
          name : String,
          single : Hash(String, Node),
          resolved : Hash(String, IR::Type),
          class_constants : Set(String),
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
        ) : Bool
          translator = Translator.new(table, file, contracts, provider, constants: resolved)
          type = translator.type_of(single[name], name)
          return false if translator.unresolved_constants.any? { |read| single.has_key?(read) && !resolved.has_key?(read) }

          resolved[name] = type
          class_constants.concat(translator.class_constants)
          true
        end

        # `alias new old`, keyed by owner and name.  An alias adds no body of its
        # own: it is a second name for a method the file already defines, so the
        # call resolves to the target and the target is what gets proved.  A
        # `alias $new $old` is the same idea over globals, which belong to no
        # class, so its key is the name alone.
        private def alias_maps(tree : Node) : Tuple(Hash(String, String), Hash(String, String))
          found = [] of Tuple(AliasNode, String?)
          collect_aliases(tree, found)
          # catalyst:disable CAT-038
          methods = Hash(String, String).new(initial_capacity: found.size)
          # catalyst:disable CAT-038
          globals = Hash(String, String).new(initial_capacity: found.size)
          found.each do |node, owner|
            if node.global?
              globals[node.name] = node.target
            else
              methods["#{owner}/#{node.name}/#{node.class_method?}"] = node.target
            end
          end
          {methods, globals}
        end

        private def collect_aliases(node : Node?, found : Array(Tuple(AliasNode, String?)), owner : String? = nil) : Nil
          case node
          when Nil
            nil
          when ModuleNode, ClassNode
            collect_aliases(node.body, found, qualify(owner, node.name))
          when SeqNode
            node.nodes.each { |child| collect_aliases(child, found, owner) }
          when AliasNode
            found << {node, owner}
          end
        end

        # Constant assignments anywhere but inside a method.  A method body is
        # walked by the translator, which refuses a constant assignment there.
        private def collect_constants(node : Node?, writes : Hash(String, Array(Node)), owner : String = "") : Nil
          case node
          when Nil, DefNode
            nil
          when ModuleNode, ClassNode
            collect_constants(node.body, writes, owner.empty? ? node.name : "#{owner}::#{node.name}")
          when SeqNode
            node.nodes.each { |child| collect_constants(child, writes, owner) }
          when ConstantWriteNode
            (writes[node.name] ||= [] of Node) << node.value
            # A write inside a class is also the constant a caller names by the
            # whole path, so the table knows both spellings of it.
            qualified = owner.empty? ? nil : "#{owner}::#{node.name}"
            (writes[qualified] ||= [] of Node) << node.value if qualified
          end
        end

        private def contracted(defs : Array(Tuple(DefNode, String?))) : Int32
          defs.count { |node, _owner| !node.return_type.nil? }
        end

        private def scan_definitions(tree : Node) : Definitions
          scan = Definitions.new
          each_def(tree, scan)
          scan
        end

        private def each_def(node : Node?, scan : Definitions, owner : String? = nil) : Nil
          return unless node
          case node
          when ModuleNode, ClassNode
            name = qualify(owner, node.name)
            scan.owners << name
            each_def(node.body, scan, name)
          when SeqNode
            node.nodes.each { |child| each_def(child, scan, owner) }
          when DefNode
            collect_def(node, owner, scan)
          when CallNode
            collect_accessor_keys(node, owner, scan.method_keys)
          when UnsupportedNode
            scan.cutoffs << IR::CutoffEvent.new(node.reason, FILE_SYMBOL, node.detail, node.span)
          end
        end

        private def collect_def(node : DefNode, owner : String?, scan : Definitions) : Nil
          scan.defs << {node, owner}
          key = method_key(owner, node.name, node.class_method?)
          scan.def_keys << key
          scan.method_keys << key
        end

        # `attr_reader :name` defines a method the tree has no DefNode for, so a
        # declaration naming it exists in the source even though there is no def.
        private def collect_accessor_keys(node : CallNode, owner : String?, method_keys : Set(String)) : Nil
          return unless owner && node.receiver.nil?
          readers = {"attr_reader", "attr_accessor", "attr"}.includes?(node.name)
          writers = {"attr_writer", "attr_accessor"}.includes?(node.name)
          return unless readers || writers
          names = node.args.compact_map(&.as?(LitNode)).compact_map { |literal| literal_name(literal.value) }
          names.each do |name|
            method_keys << method_key(owner, name, false) if readers
            method_keys << method_key(owner, "#{name}=", false) if writers
          end
        end

        private def literal_name(value : IR::LiteralValue) : String?
          case value
          when String            then value
          when IR::SymbolLiteral then value.name
          when Symbol            then value.to_s
          end
        end

        # `Outer::Inner` for a nested type, the bare name at the top level.
        private def qualify(owner : String?, name : String) : String
          owner ? "#{owner}::#{name}" : name
        end
      end
    end
  end
end
