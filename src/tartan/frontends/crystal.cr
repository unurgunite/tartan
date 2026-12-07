require "../ir"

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
      struct Result
        getter methods : Array(IR::Method)
        getter cutoffs : Array(Cutoff)

        def initialize(@methods : Array(IR::Method), @cutoffs : Array(Cutoff))
        end
      end

      module Frontend
        extend self

        def translate_file(path : String) : Result
          translate(File.read(path), path)
        end

        def translate(source : String, file : String) : Result
          tree = Adapter.parse(source, file)
          table = SymbolTable.build(tree)
          defs = [] of DefNode
          each_def(tree, defs)
          methods = [] of IR::Method
          cutoffs = [] of Cutoff
          defs.each do |node|
            translator = Translator.new(table, file)
            methods << translator.translate(node)
            cutoffs.concat(translator.cutoffs)
          end
          Result.new(methods, cutoffs)
        end

        private def each_def(node : Node?, collected : Array(DefNode)) : Nil
          case node
          when Nil
            nil
          when ModuleNode, ClassNode
            each_def(node.body, collected)
          when SeqNode
            node.nodes.each { |child| each_def(child, collected) }
          when DefNode
            collected << node
          end
        end
      end
    end
  end
end
