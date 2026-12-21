require "../../ir"
require "./bridge_node"
require "./lean_string"
require "./pure_sequence"

module Tartan
  module Backends
    module Lean4
      # Encodes the pure IR fragment as a `Tartan.IR.Expr` term.  The emitted
      # module writes this term, the semantic term from `SemanticExpr`, and a
      # `rfl` equality between the semantic term and `Tartan.IR.lower` applied
      # to this term, so the kernel checks that both Crystal encoders agree
      # with the reference lowering.  Exceptions, loops and phis stay outside
      # the bridge and return `nil`.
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
          else
            translate_opaque(normalized)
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
          rest = exprs[1..]
          body = translate_sequence(rest)
          return unless body
          return unless first.is_a?(IR::Assign)

          value = translate_expr(first.value)
          return unless value

          "(Tartan.IR.Expr.seq (Tartan.IR.Expr.assign #{LeanString.escape(first.name)} #{value}) #{body})"
        end

        private def translate_branch(expr : IR::Branch) : String?
          return translate_narrow(expr) unless expr.predicate == IR::Predicate::Truthy
          return unless expr.subject.static_type.normalize.is_a?(IR::Type::BoolTy)

          cond = translate_expr(expr.subject)
          then_branch = translate_expr(expr.then_branch)
          else_branch = translate_expr(expr.else_branch)
          return unless cond && then_branch && else_branch

          "(Tartan.IR.Expr.ite #{cond} #{then_branch} #{else_branch})"
        end

        private def translate_narrow(expr : IR::Branch) : String?
          subject = expr.subject
          return unless subject.is_a?(IR::Var)

          kind = BridgeNode.narrow_kind(expr.predicate)
          test_type = BridgeNode.narrow_test_type(expr)
          return unless kind && test_type

          cond = translate_expr(subject)
          then_branch = translate_expr(expr.then_branch)
          else_branch = translate_expr(expr.else_branch)
          return unless cond && then_branch && else_branch

          "(Tartan.IR.Expr.narrow #{kind} #{cond} (#{test_type.normalize.to_lean}) #{then_branch} #{else_branch})"
        end

        private def translate_return(expr : IR::Return) : String?
          value = translate_expr(expr.value)
          value ? "(Tartan.IR.Expr.ret #{value})" : nil
        end

        private def translate_opaque(expr : IR::Expr) : String?
          effect = BridgeNode.effect_of(expr)
          return unless effect

          tag, type = effect
          parts = BridgeNode.effect_parts(expr)
          return unless parts.all? { |part| BridgeNode.atomic?(part) }
          "(Tartan.IR.Expr.effect #{LeanString.escape(tag)} (#{type.normalize.to_lean}))"
        end
      end
    end
  end
end
