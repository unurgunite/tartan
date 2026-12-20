require "../../ir"
require "./emitter"

module Tartan
  module Backends
    module Lean4
      # One Lean module for every method of a file.
      #
      # Each method sits in its own namespace, so two classes that define the
      # same method name cannot collide, and one run of `lake env lean` checks
      # the whole file.  If that run fails, the caller falls back to per-method
      # runs, which is slower but tells exactly which method broke.
      class BatchEmitter
        DEFAULT_NAMESPACE = "Tartan.Batch"

        # One method inside the batch module.
        struct Item
          getter method : IR::Method
          getter namespace : String

          def initialize(@method : IR::Method, @namespace : String)
          end
        end

        getter source : String
        getter items : Array(Item)

        def initialize(methods : Array(IR::Method), namespace : String = DEFAULT_NAMESPACE)
          emitter = Emitter.new
          items = [] of Item
          source = String.build do |io|
            io << "import Tartan.Types\n"
            io << "import Tartan.Subtyping\n"
            io << "import Tartan.Semantics\n" if methods.any? { |method| SemanticExpr.translate(method) }
            io << "import Tartan.Hypotheses\n" if methods.any? { |method| !method.hypotheses.empty? }
            io << '\n'
            methods.each_with_index do |method, index|
              item_namespace = "#{namespace}.M#{index}"
              items << Item.new(method, item_namespace)
              emitter.emit_namespaced(io, method, item_namespace)
              io << '\n'
            end
          end
          @items = items
          @source = source
        end
      end
    end
  end
end
