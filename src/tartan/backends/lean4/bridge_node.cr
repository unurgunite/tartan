require "../../ir"

module Tartan
  module Backends
    module Lean4
      # The shape both encoders share: which IR nodes lower as an opaque
      # effect, what tag names them, and how a narrowing branch is spelled.
      # Keeping this in one place keeps `SemanticExpr` and `SemanticIR` in
      # step, which is what the agreement theorem demands.
      module BridgeNode
        extend self

        # The tag and recorded result type of an opaque node, or nil when the
        # node is outside the bridge.
        def effect_of(expr : IR::Expr) : Tuple(String, IR::Type)?
          case expr
          when IR::Call
            {"call:#{expr.callee}", expr.return_type}
          when IR::IvarRead
            {"ivar:#{expr.name}", expr.static_type}
          when IR::IvarWrite
            {"ivar-write:#{expr.name}", expr.static_type}
          when IR::GlobalRead
            {"global:#{expr.name}", expr.static_type}
          when IR::GlobalWrite
            {"global-write:#{expr.name}", expr.static_type}
          when IR::ConstantRead
            {"const:#{expr.name}", expr.static_type}
          when IR::EqLiteral
            {"eq-literal", expr.static_type}
          when IR::RespondsTo
            {"responds-to:#{expr.method_name}", expr.static_type}
          end
        end

        # The values an opaque node carries.  The Lean node does not model
        # them, so the encoders only accept the ones that are already atomic.
        def effect_parts(expr : IR::Expr) : Array(IR::Expr)
          case expr
          when IR::Call
            expr.args
          when IR::IvarWrite
            [expr.value]
          when IR::GlobalWrite
            [expr.value]
          when IR::EqLiteral
            [expr.subject]
          when IR::RespondsTo
            [expr.subject]
          else
            [] of IR::Expr
          end
        end

        # The incoming binding names of a phi, or nil when an incoming value is
        # not a plain variable read.  The Lean node is nominal: it names the
        # bindings that merge.
        def phi_names(expr : IR::Expr) : Array(String)?
          return unless expr.is_a?(IR::Phi)

          names = [] of String
          expr.incoming.each do |value|
            variable = value.as?(IR::Var)
            return unless variable
            names << variable.name
          end
          names
        end

        def atomic?(expr : IR::Expr) : Bool
          expr.is_a?(IR::Literal) || expr.is_a?(IR::Var)
        end

        # The Lean name of the narrowing kind a branch predicate selects.
        def narrow_kind(predicate : IR::Predicate) : String?
          case predicate
          when IR::Predicate::IsA
            "Tartan.NarrowKind.isA"
          when IR::Predicate::IsNil
            "Tartan.NarrowKind.isNil"
          end
        end

        # The type a narrowing branch tests against.  A `nil?` check narrows to
        # `nil`, whatever the branch records.
        def narrow_test_type(expr : IR::Branch) : IR::Type?
          if expr.predicate == IR::Predicate::IsNil
            IR::Type::NilTy.new
          else
            expr.test_type
          end
        end
      end
    end
  end
end
