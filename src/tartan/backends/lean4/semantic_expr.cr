require "../../ir"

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
          translate_expr(method.body)
        end

        def translate_expr(expr : IR::Expr) : String?
          if expr.is_a?(IR::Literal)
            translate_literal(expr)
          elsif expr.is_a?(IR::Var)
            "(Tartan.Expr.var #{lean_string(expr.name)})"
          elsif expr.is_a?(IR::Seq)
            translate_sequence(expr.exprs)
          elsif expr.is_a?(IR::Branch)
            translate_branch(expr)
          elsif expr.is_a?(IR::Return)
            translate_return(expr)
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
          return translate_expr(exprs.first) if exprs.size == 1

          first = exprs.first
          rest = exprs[1..]
          body = translate_sequence(rest)
          return unless body
          return unless first.is_a?(IR::Assign)

          value = translate_expr(first.value)
          return unless value

          "(Tartan.Expr.letE #{lean_string(first.name)} #{value} #{body})"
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

        # Lean string literals accept the same escapes as JSON for the common
        # control characters; other control bytes become `\uXXXX`.
        private def lean_string(value : String) : String
          String.build do |io|
            io << '"'
            value.each_char { |char| write_escaped(io, char) }
            io << '"'
          end
        end

        private def write_escaped(io : IO, char : Char) : Nil
          case char
          when '\\'
            io << "\\\\"
          when '"'
            io << "\\\""
          when '\n'
            io << "\\n"
          when '\r'
            io << "\\r"
          when '\t'
            io << "\\t"
          else
            if char.ord < 0x20
              io << "\\u" << char.ord.to_s(16).rjust(4, '0')
            else
              io << char
            end
          end
        end
      end
    end
  end
end
