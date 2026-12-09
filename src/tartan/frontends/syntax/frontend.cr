require "../../ir"
require "../../contracts"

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

        def initialize(
          @methods : Array(IR::Method),
          @cutoffs : Array(IR::CutoffEvent),
          @file_cutoffs : Array(IR::CutoffEvent),
          @contracted_methods : Int32,
          @defs : Int32,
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
          defs.each do |node, owner|
            translate_def(node, owner, table, file, contracts, provider, untyped_params, declarations, constants, methods, cutoffs)
          end
          Result.new(methods, cutoffs, file_cutoffs, contracted(defs), defs.size)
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
        ) : Nil
          translator = Translator.new(table, file, contracts, provider, untyped_params, declarations, constants)
          methods << translator.translate(node, owner)
          cutoffs << translator.cutoffs.first unless translator.cutoffs.empty?
        rescue ex : Unsupported
          cutoffs << IR::CutoffEvent.new(ex.reason, node.name, ex.detail, ex.span || node.span)
        end

        # The type of every constant the file assigns exactly once, keyed by
        # name.  Two assignments of one name say nothing stable, so the name is
        # left out and a read of it stays `Top`.
        private def constant_types(
          tree : Node,
          table : SymbolTable,
          file : String,
          contracts : Contracts::Registry,
          provider : String,
        ) : Hash(String, IR::Type)
          writes = Hash(String, Array(Node)).new
          collect_constants(tree, writes)
          result = Hash(String, IR::Type).new
          writes.each do |name, values|
            next unless values.size == 1
            translator = Translator.new(table, file, contracts, provider)
            result[name] = translator.type_of(values.first, name)
          end
          result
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
