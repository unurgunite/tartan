require "../ir"
require "../contracts"

require "./crystal/unsupported"
require "./crystal/nodes"
require "./crystal/adapter"
require "./crystal/symbol_table"
require "./crystal/translator"

module Tartan
  module Frontends
    # The Crystal frontend.
    #
    # Translates a source file into IR methods plus the list of places where
    # the translation had to stay conservative.  Only `crystal/adapter.cr`
    # names the compiler API.
    module Crystal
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

        def initialize(
          @methods : Array(IR::Method),
          @cutoffs : Array(IR::CutoffEvent),
          @file_cutoffs : Array(IR::CutoffEvent),
          @contracted_methods : Int32,
          @defs : Int32,
        )
        end
      end

      module Frontend
        extend self

        # Symbol reported for a cutoff outside any method.
        FILE_SYMBOL = "<file>"

        def translate_file(path : String) : Result
          translate(File.read(path), path)
        end

        def translate(
          source : String,
          file : String,
          contracts : Contracts::Registry = Contracts.default,
        ) : Result
          tree = Adapter.parse(source, file)
          table = SymbolTable.build(tree)
          defs = [] of Tuple(DefNode, String?)
          file_cutoffs = [] of IR::CutoffEvent
          each_def(tree, defs, file_cutoffs)
          methods = [] of IR::Method
          cutoffs = [] of IR::CutoffEvent
          defs.each { |node, owner| translate_def(node, owner, table, file, contracts, methods, cutoffs) }
          Result.new(methods, cutoffs, file_cutoffs, contracted(defs), defs.size)
        end

        private def translate_def(
          node : DefNode,
          owner : String?,
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          methods : Array(IR::Method),
          cutoffs : Array(IR::CutoffEvent),
        ) : Nil
          translator = Translator.new(table, file, contracts)
          methods << translator.translate(node, owner)
          cutoffs << translator.cutoffs.first unless translator.cutoffs.empty?
        rescue ex : Unsupported
          cutoffs << IR::CutoffEvent.new(ex.reason, node.name, ex.detail, ex.span || node.span)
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
