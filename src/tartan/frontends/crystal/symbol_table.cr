require "./nodes"

module Tartan
  module Frontends
    module Crystal
      # Declared method signatures, keyed by name and arity.
      #
      # Only fully declared signatures are recorded.  A call to a method whose
      # parameter or return type is missing is a cutoff, not a guess.
      class SymbolTable
        # A declared method signature.
        struct Signature
          getter name : String
          getter params : Array(IR::Type)
          getter return_type : IR::Type

          def initialize(@name : String, @params : Array(IR::Type), @return_type : IR::Type)
          end
        end

        def self.build(tree : Node) : SymbolTable
          table = new
          table.collect(tree)
          table
        end

        @signatures = Hash(String, Array(Signature)).new

        def lookup(name : String, arity : Int32) : Signature?
          @signatures[name]?.try { |list| list.find { |signature| signature.params.size == arity } }
        end

        def collect(node : Node?) : Nil
          case node
          when Nil
            nil
          when ModuleNode, ClassNode
            collect(node.body)
          when SeqNode
            node.nodes.each { |child| collect(child) }
          when DefNode
            record(node)
          end
        end

        private def record(node : DefNode) : Nil
          return_type = node.return_type
          params = node.params.map(&.type)
          return if return_type.nil? || params.any?(Nil)
          signature = Signature.new(node.name, params.compact, return_type)
          (@signatures[node.name] ||= [] of Signature) << signature
        end
      end
    end
  end
end
