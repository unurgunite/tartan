require "./type"
require "./span"
require "./expr"

module Tartan
  module IR
    # A method parameter.
    struct Parameter
      getter name : String
      getter type : Type

      def initialize(@name : String, @type : Type)
      end
    end

    # A translated method.
    struct Method
      getter name : String
      getter params : Array(Parameter)
      getter return_type : Type
      getter body : Expr
      getter purity : Purity
      getter span : SourceSpan?

      def initialize(
        @name : String,
        params : Array(T),
        @return_type : Type,
        @body : Expr,
        purity : Purity? = nil,
        @span : SourceSpan? = nil,
      ) forall T
        @params = params.map { |param| param.as(Parameter) }
        @purity = purity || @body.purity
      end

      # The canonical type inferred from the body.
      def inferred_return_type : Type
        @body.static_type.normalize
      end

      # The canonical declared return type.
      def normalized_return_type : Type
        @return_type.normalize
      end
    end
  end
end
