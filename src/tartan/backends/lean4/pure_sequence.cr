require "../../ir"

module Tartan
  module Backends
    module Lean4
      # Rewrites sequences that contain early returns into the pure fragment
      # the Lean bridge covers.  A branch in statement position distributes the
      # continuation into both arms, so `return 1 if flag; 2` becomes a branch
      # whose then arm returns 1 and whose else arm evaluates to 2.  Pure
      # expressions in statement position are dropped because they have no
      # effect; an opaque node in statement position is bound to a generated
      # local so the encoder can lower it as a `letE`.  Anything outside the
      # bridge returns nil.
      module PureSequence
        extend self

        # Deterministic source of fresh local names.  Generated names contain
        # `#`, which no source local can, so they never collide with a binding
        # the frontend produced.
        private class Namer
          @index = 0

          def next_name : String
            name = "#seq#{@index}"
            @index += 1
            name
          end
        end

        def normalize(expr : IR::Expr) : IR::Expr?
          normalize_with(expr, nil, Namer.new)
        end

        # Nodes the encoders lower as an opaque value or effect.  They carry
        # their own result type, so they can stand in value position and only
        # need a binding when one of their values is discarded.
        private def opaque?(expr : IR::Expr) : Bool
          expr.is_a?(IR::Call) || expr.is_a?(IR::EqLiteral) || expr.is_a?(IR::RespondsTo) ||
            expr.is_a?(IR::IvarRead) || expr.is_a?(IR::IvarWrite) ||
            expr.is_a?(IR::GlobalRead) || expr.is_a?(IR::GlobalWrite) ||
            expr.is_a?(IR::ConstantRead) || expr.is_a?(IR::Phi) ||
            expr.is_a?(IR::Loop) || expr.is_a?(IR::Rescue)
        end

        private def normalize_with(expr : IR::Expr, continuation : IR::Expr?, namer : Namer) : IR::Expr?
          if expr.is_a?(IR::Literal) || expr.is_a?(IR::Var)
            continuation ? normalize_with(continuation, nil, namer) : expr
          elsif opaque?(expr)
            normalize_opaque(expr, continuation, namer)
          elsif expr.is_a?(IR::Raise)
            normalize_raise(expr, namer)
          elsif expr.is_a?(IR::Assign)
            normalize_assign(expr, continuation, namer)
          elsif expr.is_a?(IR::Seq)
            normalize_sequence(expr.exprs, continuation, namer)
          elsif expr.is_a?(IR::Branch)
            normalize_branch(expr, continuation, namer)
          elsif expr.is_a?(IR::Return)
            value = normalize_with(expr.value, nil, namer)
            value ? IR::Return.new(value) : nil
          end
        end

        # A raise never returns, so whatever follows it is unreachable and the
        # continuation is dropped rather than sequenced.
        private def normalize_raise(expr : IR::Raise, namer : Namer) : IR::Expr?
          value = normalize_with(expr.value, nil, namer)
          value ? IR::Raise.new(value) : nil
        end

        private def normalize_opaque(expr : IR::Expr, continuation : IR::Expr?, namer : Namer) : IR::Expr?
          return expr unless continuation

          body = normalize_with(continuation, nil, namer)
          return unless body

          IR::Seq.new([IR::Assign.new(namer.next_name, expr), body])
        end

        private def normalize_assign(expr : IR::Assign, continuation : IR::Expr?, namer : Namer) : IR::Expr?
          value = normalize_with(expr.value, nil, namer)
          return unless value
          # A binding nobody reads is dead, so the assignment keeps only the
          # value it evaluates.
          return value unless continuation

          body = normalize_with(continuation, nil, namer)
          return unless body

          IR::Seq.new([IR::Assign.new(expr.name, value), body])
        end

        private def normalize_sequence(exprs : Array(IR::Expr), continuation : IR::Expr?, namer : Namer) : IR::Expr?
          if exprs.empty?
            return unless continuation

            return normalize_with(continuation, nil, namer)
          end

          first = exprs.first
          rest = exprs[1..]
          normalize_with(first, append(rest, continuation), namer)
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

        private def normalize_branch(expr : IR::Branch, continuation : IR::Expr?, namer : Namer) : IR::Expr?
          subject = normalize_with(expr.subject, nil, namer)
          then_branch = normalize_with(expr.then_branch, continuation, namer)
          else_branch = normalize_with(expr.else_branch, continuation, namer)
          return unless subject && then_branch && else_branch

          IR::Branch.new(expr.predicate, subject, then_branch, else_branch, expr.test_type)
        end
      end
    end
  end
end
