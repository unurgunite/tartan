require "./type"
require "./span"
require "./expr"
require "./hypothesis"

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

      # The type that encloses the method, `A` or `A::B`, when the method is
      # not at the top level.
      getter owner : String?

      # True for `def self.foo`, which lives on the metaclass and not on the
      # type itself.
      getter? class_method : Bool

      # Claims the frontend could not prove, lifted into `Prop` premises of the
      # generated theorem.
      getter hypotheses : Array(Hypothesis)

      def initialize(
        @name : String,
        params : Array(T),
        @return_type : Type,
        @body : Expr,
        purity : Purity? = nil,
        @span : SourceSpan? = nil,
        hypotheses : Array(H) = [] of Hypothesis,
        @owner : String? = nil,
        @class_method : Bool = false,
      ) forall T, H
        @params = params.map { |param| param.as(Parameter) }
        @purity = purity || @body.purity
        @hypotheses = hypotheses.map { |hypothesis| hypothesis.as(Hypothesis) }
      end

      # Stable name inside a file: `A#label`, `A.label`, or the bare name when
      # the method has no owner.  Two classes may define the same method name,
      # so anything keyed by method needs this rather than `name`.
      def symbol : String
        owner = @owner
        return @name unless owner
        "#{owner}#{@class_method ? '.' : '#'}#{@name}"
      end

      # A method is conditional when at least one premise is still open.
      def conditional? : Bool
        !@hypotheses.empty?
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
