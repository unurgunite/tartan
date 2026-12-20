require "../../ir"

module Tartan
  module Backends
    module Lean4
      # Rewrites sequences that contain early returns into the pure fragment
      # the Lean bridge covers.  A branch in statement position distributes the
      # continuation into both arms, so `return 1 if flag; 2` becomes a branch
      # whose then arm returns 1 and whose else arm evaluates to 2.  Pure
      # expressions in statement position are dropped because they have no
      # effect; anything outside the pure fragment returns nil.
      module PureSequence
        extend self

        def normalize(expr : IR::Expr) : IR::Expr?
          normalize_with(expr, nil)
        end

        private def normalize_with(expr : IR::Expr, continuation : IR::Expr?) : IR::Expr?
          if expr.is_a?(IR::Literal) || expr.is_a?(IR::Var)
            continuation ? normalize(continuation) : expr
          elsif expr.is_a?(IR::Assign)
            normalize_assign(expr, continuation)
          elsif expr.is_a?(IR::Seq)
            normalize_sequence(expr.exprs, continuation)
          elsif expr.is_a?(IR::Branch)
            normalize_branch(expr, continuation)
          elsif expr.is_a?(IR::Return)
            value = normalize(expr.value)
            value ? IR::Return.new(value) : nil
          end
        end

        private def normalize_assign(expr : IR::Assign, continuation : IR::Expr?) : IR::Expr?
          return unless continuation

          value = normalize(expr.value)
          body = normalize(continuation)
          return unless value && body

          IR::Seq.new([IR::Assign.new(expr.name, value), body])
        end

        private def normalize_sequence(exprs : Array(IR::Expr), continuation : IR::Expr?) : IR::Expr?
          if exprs.empty?
            return unless continuation

            return normalize(continuation)
          end

          first = exprs.first
          rest = exprs[1..]
          normalize_with(first, append(rest, continuation))
        end

        private def append(exprs : Array(IR::Expr), continuation : IR::Expr?) : IR::Expr?
          if exprs.empty?
            continuation
          elsif continuation.nil?
            exprs.size == 1 ? exprs.first : IR::Seq.new(exprs)
          else
            IR::Seq.new(exprs + [continuation])
          end
        end

        private def normalize_branch(expr : IR::Branch, continuation : IR::Expr?) : IR::Expr?
          subject = normalize(expr.subject)
          then_branch = normalize_with(expr.then_branch, continuation)
          else_branch = normalize_with(expr.else_branch, continuation)
          return unless subject && then_branch && else_branch

          IR::Branch.new(expr.predicate, subject, then_branch, else_branch, expr.test_type)
        end
      end
    end
  end
end
