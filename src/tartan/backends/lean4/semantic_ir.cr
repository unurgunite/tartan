require "../../ir"
require "./lean_string"
require "./pure_sequence"

module Tartan
  module Backends
    module Lean4
      # Encodes the pure IR fragment as a `Tartan.IR.Expr` term.  The emitted
      # module writes this term, the semantic term from `SemanticExpr`, and a
      # `rfl` equality between the semantic term and `Tartan.IR.lower` applied
      # to this term, so the kernel checks that both Crystal encoders agree
      # with the reference lowering.  Calls, exceptions, loops and ivars stay
      # outside the fragment and return `nil`.
      module SemanticIR
        extend self

        def translate(method : IR::Method) : String?
          normalized = PureSequence.normalize(method.body)
          normalized ? translate_expr(normalized) : nil
        end

        def translate_expr(expr : IR::Expr) : String?
          normalized = PureSequence.normalize(expr)
          return unless normalized

          if normalized.is_a?(IR::Literal)
            translate_literal(normalized)
          elsif normalized.is_a?(IR::Var)
            "(Tartan.IR.Expr.var #{LeanString.escape(normalized.name)})"
          elsif normalized.is_a?(IR::Seq)
            translate_sequence(normalized.exprs)
          elsif normalized.is_a?(IR::Branch)
            translate_branch(normalized)
          elsif normalized.is_a?(IR::Return)
            translate_return(normalized)
          end
        end

        private def translate_literal(expr : IR::Literal) : String
          payload = case value = expr.value
                    when Bool
                      value ? "(some true)" : "(some false)"
                    else
                      "none"
                    end
          type_lean = expr.static_type.normalize.to_lean
          "(Tartan.IR.Expr.lit (#{type_lean}) #{payload})"
        end

        private def translate_sequence(exprs : Array(IR::Expr)) : String?
          return if exprs.empty?
          return translate_expr(exprs.first) if exprs.size == 1

          first = exprs.first
          rest = translate_sequence(exprs[1..])
          return unless rest
          return unless first.is_a?(IR::Assign)

          value = translate_expr(first.value)
          return unless value

          "(Tartan.IR.Expr.seq (Tartan.IR.Expr.assign #{LeanString.escape(first.name)} #{value}) #{rest})"
        end

        private def translate_branch(expr : IR::Branch) : String?
          return unless expr.predicate == IR::Predicate::Truthy
          return unless expr.subject.static_type.normalize.is_a?(IR::Type::BoolTy)

          cond = translate_expr(expr.subject)
          then_branch = translate_expr(expr.then_branch)
          else_branch = translate_expr(expr.else_branch)
          return unless cond && then_branch && else_branch

          "(Tartan.IR.Expr.ite #{cond} #{then_branch} #{else_branch})"
        end

        private def translate_return(expr : IR::Return) : String?
          value = translate_expr(expr.value)
          value ? "(Tartan.IR.Expr.ret #{value})" : nil
        end
      end
    end
  end
end
