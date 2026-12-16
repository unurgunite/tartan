require "../../ir"
require "../../contracts"
require "../../premises"

require "./unsupported"
require "./nodes"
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
        # Open premises with the type behind them, ready to be checked against a
        # running program.
        getter premises : Array(Premises::Premise)
        # Non-fatal contradictions noticed while translating, such as a
        # declaration whose promised return type the body cannot produce.
        getter warnings : Array(String)

        def initialize(
          @methods : Array(IR::Method),
          @cutoffs : Array(IR::CutoffEvent),
          @file_cutoffs : Array(IR::CutoffEvent),
          @contracted_methods : Int32,
          @defs : Int32,
          @unused_declarations : Array(Contracts::Declarations::Signature) = [] of Contracts::Declarations::Signature,
          @premises : Array(Premises::Premise) = [] of Premises::Premise,
          @warnings : Array(String) = [] of String,
        )
        end
      end

      # Walks a neutral tree and produces IR.
      #
      # Every language shares this walk; an adapter only supplies the tree, so
      # a new frontend is a parser and a node mapping, not a second translator.
      module Frontend
        extend self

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
          getter owners : Set(String)

          def initialize(
            @file, @table, @defs, @file_cutoffs, @constants, @callees,
            @contracts, @provider, @untyped_params, @declarations, @global_aliases, @class_constants,
            @owners,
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
        ) : Result
          context = build_context(tree, file, contracts, provider, untyped_params, declarations)
          methods = [] of IR::Method
          cutoffs = [] of IR::CutoffEvent
          used = translate_defs(context, methods, cutoffs)
          Result.new(
            methods, cutoffs, context.file_cutoffs, contracted(context.defs), context.defs.size,
            unused(declarations, used), premises(methods, context.constants),
            declaration_warnings(methods, declarations),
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
        ) : Context
          table = SymbolTable.build(tree)
          defs = [] of Tuple(DefNode, String?)
          file_cutoffs = [] of IR::CutoffEvent
          each_def(tree, defs, file_cutoffs)
          owners = file_owners(tree)
          aliases, global_aliases = alias_maps(tree)
          constants, class_constants = constant_types(tree, table, file, contracts, provider)
          callees = CalleeTypes.resolve(tree, defs, table, file, contracts, provider, untyped_params, declarations, constants, aliases)
          Context.new(
            file, table, defs, file_cutoffs, constants, callees, contracts, provider, untyped_params, declarations,
            global_aliases, class_constants, owners,
          )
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
          methods.compact_map do |method|
            signature = declarations.lookup(method.owner, method.name, method.class_method?)
            next unless signature && signature.bindable?
            declared = signature.return_type.normalize
            inferred = method.body.static_type.normalize
            next unless IR::Type.refutable?(inferred, declared)
            "declaration for #{signature.symbol} promises #{declared.to_lean}, the body yields #{inferred.to_lean}"
          end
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
        ) : Array(Contracts::Declarations::Signature)
          used = [] of Contracts::Declarations::Signature
          context.defs.each do |node, owner|
            signature = translate_def(context, node, owner, methods, cutoffs)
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
        ) : Contracts::Declarations::Signature?
          translator = translator_for(context)
          methods << translator.translate(node, owner)
          cutoffs << translator.cutoffs.first unless translator.cutoffs.empty?
          translator.used_declaration
        rescue ex : Unsupported
          symbol = IR::Method.symbol_for(owner, node.name, node.class_method?)
          cutoffs << IR::CutoffEvent.new(ex.reason, symbol, ex.detail, ex.span || node.span)
          nil
        rescue ex : InternalError
          # A translator bug costs the method it happened in, not the file: the
          # rest of the file still reaches the IR, and the report names the
          # method rather than aborting the run.
          symbol = IR::Method.symbol_for(owner, node.name, node.class_method?)
          cutoffs << IR::CutoffEvent.new(InternalError::REASON, symbol, "internal error: #{ex.detail}", ex.span || node.span)
          nil
        end

        private def translator_for(context : Context) : Translator
          translator = Translator.new(
            context.table, context.file, context.contracts, context.provider,
            context.untyped_params?, context.declarations, context.constants,
          )
          translator.callee_types = context.callees
          translator.global_aliases = context.global_aliases
          translator.class_constants = context.class_constants
          translator.class_ivars = context.callees.class_ivars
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
          single = Hash(String, Node).new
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
          methods = Hash(String, String).new
          globals = Hash(String, String).new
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

        private def each_def(
          node : Node?,
          collected : Array(Tuple(DefNode, String?)),
          cutoffs : Array(IR::CutoffEvent),
          owner : String? = nil,
        ) : Nil
          case node
          when Nil
            nil
          when ModuleNode, ClassNode
            each_def(node.body, collected, cutoffs, qualify(owner, node.name))
          when SeqNode
            node.nodes.each { |child| each_def(child, collected, cutoffs, owner) }
          when DefNode
            collected << {node, owner}
          when UnsupportedNode
            cutoffs << IR::CutoffEvent.new(node.reason, FILE_SYMBOL, node.detail, node.span)
          end
        end

        private def file_owners(tree : Node) : Set(String)
          owners = Set(String).new
          collect_classes(tree, owners)
          owners
        end

        # Every class or module the file opens, nested names qualified.
        private def collect_classes(node : Node?, owners : Set(String), owner : String? = nil) : Nil
          case node
          when Nil, DefNode
            nil
          when ModuleNode, ClassNode
            name = qualify(owner, node.name)
            owners << name
            collect_classes(node.body, owners, name)
          when SeqNode
            node.nodes.each { |child| collect_classes(child, owners, owner) }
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
