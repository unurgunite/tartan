require "../ir"

module Tartan
  module Diagnostics
    # A finite counterexample for a refuted obligation.
    #
    # The witness is a value of the inferred type. It does not have to be the
    # value a particular call returns, because the obligation is about types:
    # when the inferred and declared types are different primitives no value of
    # one type can have the other, and one representative value is enough to
    # show the gap.
    module Witness
      extend self

      def describe(method : IR::Method) : String?
        inferred = method.body.static_type.normalize
        declared = method.return_type.normalize
        return unless IR::Type.refutable?(inferred, declared)
        value = literal_value(method.body) || representative(inferred)
        return unless value
        "#{value} : #{inferred.to_lean} is not a #{declared.to_lean}"
      end

      private def literal_value(expression : IR::Expr) : String?
        literal = expression.as?(IR::Literal)
        return unless literal
        render(literal.value)
      end

      private def representative(type : IR::Type) : String?
        case type
        when IR::Type::NilTy    then "nil"
        when IR::Type::BoolTy   then "true"
        when IR::Type::IntTy    then "0"
        when IR::Type::FloatTy  then "0.0"
        when IR::Type::StringTy then %("")
        when IR::Type::SymbolTy then ":example"
        end
      end

      private def render(value : IR::LiteralValue) : String
        case value
        when Nil               then "nil"
        when String            then IR::Type.lean_string(value)
        when Symbol            then ":#{value}"
        when IR::SymbolLiteral then ":#{value.name}"
        else                        value.to_s
        end
      end
    end
  end
end
