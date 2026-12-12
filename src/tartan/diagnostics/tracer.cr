require "../ir"

module Tartan
  module Diagnostics
    # Produces a readable branch trace for a method body.  The trace gives the
    # user the IR shape and the source spans that led to the failed obligation.
    module Tracer
      extend self

      def trace(expr : IR::Expr) : Array(String)
        lines = [] of String
        append(lines, expr, 0)
        lines
      end

      private def append(lines : Array(String), expr : IR::Expr, depth : Int32) : Nil
        case expr
        when IR::Branch, IR::Rescue, IR::Loop
          append_control(lines, expr, depth)
        when IR::Assign, IR::Call, IR::Return, IR::Phi, IR::IvarWrite, IR::Raise
          append_value(lines, expr, depth)
        else
          append_simple(lines, expr, depth)
        end
      end

      private def append_simple(lines : Array(String), expr : IR::Expr, depth : Int32) : Nil
        case expr
        when IR::Literal
          line(lines, depth, "literal #{type(expr)}")
        when IR::Var
          line(lines, depth, "var #{expr.name}: #{type(expr)}")
        when IR::EqLiteral
          line(lines, depth, "eq_literal #{type(expr)}")
        when IR::RespondsTo
          line(lines, depth, "responds_to #{expr.method_name} -> #{type(expr)}")
        when IR::IvarRead
          line(lines, depth, "read @#{expr.name}: #{type(expr)}")
        when IR::GlobalRead
          line(lines, depth, "read #{expr.name}: #{type(expr)}")
        when IR::ConstantRead
          line(lines, depth, "read #{expr.name}: #{type(expr)}")
        else
          line(lines, depth, "unknown #{expr.class}")
        end
      end

      private def append_value(lines : Array(String), expr : IR::Expr, depth : Int32) : Nil
        case expr
        when IR::Assign
          append_child(lines, depth, "assign #{expr.name} = #{type(expr)}", expr.value)
        when IR::Call
          line(lines, depth, "call #{expr.callee}(#{expr.args.size} args) -> #{type(expr)}")
          expr.args.each { |arg| append(lines, arg, depth + 1) }
        when IR::Return
          append_child(lines, depth, "return #{type(expr)}", expr.value)
        when IR::Phi
          line(lines, depth, "phi #{expr.name} <- #{type(expr)}")
          expr.incoming.each { |value| append(lines, value, depth + 1) }
        when IR::IvarWrite
          append_child(lines, depth, "write @#{expr.name} = #{type(expr)}", expr.value)
        when IR::Raise
          append_child(lines, depth, "raise #{type(expr)}", expr.value)
        else
          line(lines, depth, "unknown #{expr.class}")
        end
      end

      private def append_control(lines : Array(String), expr : IR::Expr, depth : Int32) : Nil
        case expr
        when IR::Branch
          append_branch(lines, expr, depth)
        when IR::Rescue
          append_rescue(lines, expr, depth)
        when IR::Loop
          append_loop(lines, expr, depth)
        else
          line(lines, depth, "unknown #{expr.class}")
        end
      end

      private def append_branch(lines : Array(String), expr : IR::Branch, depth : Int32) : Nil
        test = expr.test_type.try(&.to_lean) || "?"
        line(lines, depth, "branch #{expr.predicate} #{test}#{span_text(expr)}")
        line(lines, depth + 1, "subject: #{type(expr.subject)}")
        append(lines, expr.subject, depth + 2)
        line(lines, depth + 1, "then:")
        append(lines, expr.then_branch, depth + 2)
        line(lines, depth + 1, "else:")
        append(lines, expr.else_branch, depth + 2)
      end

      private def append_rescue(lines : Array(String), expr : IR::Rescue, depth : Int32) : Nil
        line(lines, depth, "rescue #{type(expr)}#{span_text(expr)}")
        line(lines, depth + 1, "body:")
        append(lines, expr.body, depth + 2)
        line(lines, depth + 1, "rescue_body:")
        append(lines, expr.rescue_body, depth + 2)
      end

      private def append_loop(lines : Array(String), expr : IR::Loop, depth : Int32) : Nil
        line(lines, depth, "loop #{type(expr)}#{span_text(expr)}")
        line(lines, depth + 1, "condition:")
        append(lines, expr.condition, depth + 2)
        line(lines, depth + 1, "body:")
        append(lines, expr.body, depth + 2)
      end

      private def append_child(lines : Array(String), depth : Int32, text : String, child : IR::Expr) : Nil
        line(lines, depth, text)
        append(lines, child, depth + 1)
      end

      private def line(lines : Array(String), depth : Int32, text : String) : Nil
        lines << "#{"  " * depth}#{text}"
      end

      private def type(expr : IR::Expr) : String
        expr.static_type.to_lean
      end

      private def span_text(expr : IR::Expr) : String
        span = expr.span
        return "" unless span
        " at #{span.file}:#{span.start_line}:#{span.start_column}"
      end
    end
  end
end
