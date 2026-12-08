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
          defs = [] of DefNode
          file_cutoffs = [] of IR::CutoffEvent
          each_def(tree, defs, file_cutoffs)
          methods = [] of IR::Method
          cutoffs = [] of IR::CutoffEvent
          defs.each { |node| translate_def(node, table, file, contracts, methods, cutoffs) }
          Result.new(methods, cutoffs, file_cutoffs, contracted(defs), defs.size)
        end

        private def translate_def(
          node : DefNode,
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          methods : Array(IR::Method),
          cutoffs : Array(IR::CutoffEvent),
        ) : Nil
          translator = Translator.new(table, file, contracts)
          methods << translator.translate(node)
          cutoffs << translator.cutoffs.first unless translator.cutoffs.empty?
        rescue ex : Unsupported
          cutoffs << IR::CutoffEvent.new(ex.reason, node.name, ex.detail, ex.span || node.span)
        end

        private def contracted(defs : Array(DefNode)) : Int32
          defs.count { |node| !node.return_type.nil? }
        end

        private def each_def(node : Node?, collected : Array(DefNode), cutoffs : Array(IR::CutoffEvent)) : Nil
          case node
          when Nil
            nil
          when ModuleNode, ClassNode
            each_def(node.body, collected, cutoffs)
          when SeqNode
            node.nodes.each { |child| each_def(child, collected, cutoffs) }
          when DefNode
            collected << node
          when UnsupportedNode
            cutoffs << IR::CutoffEvent.new(node.reason, FILE_SYMBOL, node.detail, node.span)
          end
        end
      end
    end
  end
end
