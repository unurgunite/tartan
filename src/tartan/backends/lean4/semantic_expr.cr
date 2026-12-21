require "../../ir"
require "./bridge_node"
require "./lean_string"
require "./pure_sequence"

module Tartan
  module Backends
    module Lean4
      # Translates the pure IR fragment into a `Tartan.Expr` term from
      # `Tartan.Semantics`.  The fragment covers literals, variables, assignment
      # sequences (`letE`), boolean branches (`ite`), narrowing branches
      # (`narrow`), returns, and opaque nodes (`effect`).  An opaque call, read
      # or write keeps its recorded result type and is discharged by a
      # hypothesis; its values are not modelled, so a node whose values are
      # themselves outside the fragment is refused.  Exceptions, loops and
      # phis return `nil` so the emitter leaves them out of the semantic bridge
      # instead of guessing.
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
          else
            translate_tail(normalized) || translate_opaque(normalized)
          end
        end

        # Raises, rescues, loops and phis lower to their own terms; anything
        # else falls through to the opaque effect encoder.
        private def translate_tail(expr : IR::Expr) : String?
          if expr.is_a?(IR::Raise)
            translate_raise(expr)
          elsif expr.is_a?(IR::Rescue)
            translate_rescue(expr)
          elsif expr.is_a?(IR::Loop)
            translate_loop(expr)
          elsif expr.is_a?(IR::Phi)
            translate_phi(expr)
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
          return translate_narrow(expr) unless expr.predicate == IR::Predicate::Truthy
          return unless expr.subject.static_type.normalize.is_a?(IR::Type::BoolTy)

          cond = translate_expr(expr.subject)
          then_branch = translate_expr(expr.then_branch)
          else_branch = translate_expr(expr.else_branch)
          return unless cond && then_branch && else_branch

          "(Tartan.Expr.ite #{cond} #{then_branch} #{else_branch})"
        end

        # A narrowing branch narrows the subject variable in its then arm, so
        # the Lean rule needs the subject to be a variable read.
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

          "(Tartan.Expr.narrow #{kind} #{cond} (#{test_type.normalize.to_lean}) #{then_branch} #{else_branch})"
        end

        private def translate_raise(expr : IR::Raise) : String?
          value = translate_expr(expr.value)
          value ? "(Tartan.Expr.raiseException #{value})" : nil
        end

        private def translate_rescue(expr : IR::Rescue) : String?
          body = translate_expr(expr.body)
          handler = translate_expr(expr.rescue_body)
          return unless body && handler

          "(Tartan.Expr.rescue #{body} #{handler})"
        end

        private def translate_loop(expr : IR::Loop) : String?
          cond = translate_expr(expr.condition)
          body = translate_expr(expr.body)
          return unless cond && body

          "(Tartan.Expr.loop #{cond} #{body})"
        end

        # A phi names the bindings that merge, so every incoming value has to be
        # a plain variable read.
        private def translate_phi(expr : IR::Phi) : String?
          return unless BridgeNode.phi_names(expr)

          "(Tartan.Expr.effect \"phi\" (#{expr.static_type.normalize.to_lean}))"
        end

        private def translate_return(expr : IR::Return) : String?
          value = translate_expr(expr.value)
          value ? "(Tartan.Expr.ret #{value})" : nil
        end

        # An opaque node is typed by its recorded result type and discharged by
        # the hypothesis the emitter records for it.
        private def translate_opaque(expr : IR::Expr) : String?
          effect = BridgeNode.effect_of(expr)
          return unless effect

          tag, type = effect
          parts = BridgeNode.effect_parts(expr)
          return unless parts.all? { |part| BridgeNode.atomic?(part) }
          "(Tartan.Expr.effect #{LeanString.escape(tag)} (#{type.normalize.to_lean}))"
        end
      end
    end
  end
end
