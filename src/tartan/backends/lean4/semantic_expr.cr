require "../../ir"
require "./lean_string"
require "./pure_sequence"

module Tartan
  module Backends
    module Lean4
      # Translates the pure IR fragment into a `Tartan.Expr` term from
      # `Tartan.Semantics`.  The fragment covers literals, variables, assignment
      # sequences (`letE`), boolean branches (`ite`), and returns.  Calls,
      # exceptions, loops, and instance-variable operations return `nil` so the
      # emitter leaves them out of the semantic bridge instead of guessing.
      module SemanticExpr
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
            "(Tartan.Expr.var #{LeanString.escape(normalized.name)})"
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
          "(Tartan.Expr.lit (#{type_lean}) #{payload})"
        end

        private def translate_sequence(exprs : Array(IR::Expr)) : String?
          return if exprs.empty?
          return translate_expr(exprs.first) if exprs.size == 1

          first = exprs.first
          rest = exprs[1..]
          body = translate_sequence(rest)
          return unless body
          return unless first.is_a?(IR::Assign)

          value = translate_expr(first.value)
          return unless value

          "(Tartan.Expr.letE #{LeanString.escape(first.name)} #{value} #{body})"
        end

        private def translate_branch(expr : IR::Branch) : String?
          return unless expr.predicate == IR::Predicate::Truthy
          return unless expr.subject.static_type.normalize.is_a?(IR::Type::BoolTy)

          cond = translate_expr(expr.subject)
          then_branch = translate_expr(expr.then_branch)
          else_branch = translate_expr(expr.else_branch)
          return unless cond && then_branch && else_branch

          "(Tartan.Expr.ite #{cond} #{then_branch} #{else_branch})"
        end

        private def translate_return(expr : IR::Return) : String?
          value = translate_expr(expr.value)
          value ? "(Tartan.Expr.ret #{value})" : nil
        end
      end
    end
  end
end
