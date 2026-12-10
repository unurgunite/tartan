require "../../ir"
require "../../contracts"
require "../../premises"

require "./unsupported"
require "./nodes"
require "./symbol_table"
require "./translator"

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

        def initialize(
          @methods : Array(IR::Method),
          @cutoffs : Array(IR::CutoffEvent),
          @file_cutoffs : Array(IR::CutoffEvent),
          @contracted_methods : Int32,
          @defs : Int32,
          @unused_declarations : Array(Contracts::Declarations::Signature) = [] of Contracts::Declarations::Signature,
          @premises : Array(Premises::Premise) = [] of Premises::Premise,
        )
        end
      end

      # Walks a neutral tree and produces IR.
      #
      # Every language shares this walk; an adapter only supplies the tree, so
      # a new frontend is a parser and a node mapping, not a second translator.
      module Frontend
        extend self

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
          table = SymbolTable.build(tree)
          defs = [] of Tuple(DefNode, String?)
          file_cutoffs = [] of IR::CutoffEvent
          each_def(tree, defs, file_cutoffs)
          methods = [] of IR::Method
          cutoffs = [] of IR::CutoffEvent
          constants = constant_types(tree, table, file, contracts, provider)
          used = translate_defs(defs, table, file, contracts, provider, untyped_params, declarations, constants, methods, cutoffs)
          Result.new(
            methods, cutoffs, file_cutoffs, contracted(defs), defs.size, unused(declarations, used),
            premises(methods, constants),
          )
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
          defs : Array(Tuple(DefNode, String?)),
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
          untyped_params : Bool,
          declarations : Contracts::Declarations::Set?,
          constants : Hash(String, IR::Type),
          methods : Array(IR::Method),
          cutoffs : Array(IR::CutoffEvent),
        ) : Array(Contracts::Declarations::Signature)
          used = [] of Contracts::Declarations::Signature
          defs.each do |node, owner|
            signature = translate_def(
              node, owner, table, file, contracts, provider, untyped_params, declarations, constants, methods, cutoffs,
            )
            used << signature if signature
          end
          used
        end

        private def translate_def(
          node : DefNode,
          owner : String?,
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
          untyped_params : Bool,
          declarations : Contracts::Declarations::Set?,
          constants : Hash(String, IR::Type),
          methods : Array(IR::Method),
          cutoffs : Array(IR::CutoffEvent),
        ) : Contracts::Declarations::Signature?
          translator = Translator.new(table, file, contracts, provider, untyped_params, declarations, constants)
          methods << translator.translate(node, owner)
          cutoffs << translator.cutoffs.first unless translator.cutoffs.empty?
          translator.used_declaration
        rescue ex : Unsupported
          cutoffs << IR::CutoffEvent.new(ex.reason, node.name, ex.detail, ex.span || node.span)
          nil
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
        ) : Hash(String, IR::Type)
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
        ) : Hash(String, IR::Type)
          resolved = Hash(String, IR::Type).new
          pending = single.keys
          loop do
            progressed = pending.any? { |name| resolve_constant(name, single, resolved, table, file, contracts, provider) }
            pending = pending.reject { |name| resolved.has_key?(name) }
            break if pending.empty? || !progressed
          end
          resolved
        end

        # Types one constant, unless its initializer reads a constant this file
        # assigns but has not resolved yet.  Returns whether it made progress.
        private def resolve_constant(
          name : String,
          single : Hash(String, Node),
          resolved : Hash(String, IR::Type),
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
        ) : Bool
          translator = Translator.new(table, file, contracts, provider, constants: resolved)
          type = translator.type_of(single[name], name)
          return false if translator.unresolved_constants.any? { |read| single.has_key?(read) && !resolved.has_key?(read) }

          resolved[name] = type
          true
        end

        # Constant assignments anywhere but inside a method.  A method body is
        # walked by the translator, which refuses a constant assignment there.
        private def collect_constants(node : Node?, writes : Hash(String, Array(Node))) : Nil
          case node
          when Nil, DefNode
            nil
          when ModuleNode, ClassNode
            collect_constants(node.body, writes)
          when SeqNode
            node.nodes.each { |child| collect_constants(child, writes) }
          when ConstantWriteNode
            (writes[node.name] ||= [] of Node) << node.value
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

        # `Outer::Inner` for a nested type, the bare name at the top level.
        private def qualify(owner : String?, name : String) : String
          owner ? "#{owner}::#{name}" : name
        end
      end
    end
  end
end
