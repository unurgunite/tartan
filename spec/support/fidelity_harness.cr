require "../../src/tartan"

module Tartan
  module SpecSupport
    # Turns a translated file into a small, human-readable outline of its IR.
    #
    # The outline is compared with hand-written expectations in the fidelity
    # spec.  It is deliberately independent of the serializer: it records the
    # node kinds, branch predicates, call targets and types a reader can check
    # against the source, so a missing branch, widened type or dropped call
    # shows up as a missing line.
    module FidelityHarness
      extend self

      def outline(result : Tartan::Frontends::Syntax::Result) : Array(String)
        lines = [] of String
        result.methods.each { |method| write_method(lines, method) }
        (result.cutoffs + result.file_cutoffs).each do |cutoff|
          lines << "cutoff #{cutoff.reason.to_token} #{cutoff.symbol}"
        end
        lines
      end

      def missing(result : Tartan::Frontends::Syntax::Result, expected : Array(String)) : Array(String)
        actual = outline(result)
        expected.reject { |line| actual.includes?(line) }
      end

      def type_label(type : Tartan::IR::Type) : String
        case type
        when Tartan::IR::Type::Nominal
          nominal_label(type)
        when Tartan::IR::Type::Union
          union_label(type.members, "|")
        when Tartan::IR::Type::Intersection
          union_label(type.members, "&")
        when Tartan::IR::Type::Tuple
          "Tuple[#{type.elems.map { |elem| type_label(elem) }.join(", ")}]"
        when Tartan::IR::Type::Proc
          "Proc[#{type.params.map { |param| type_label(param) }.join(", ")} -> #{type.ret}]"
        else
          primitive_label(type)
        end
      end

      private def primitive_label(type : Tartan::IR::Type) : String
        case type
        when Tartan::IR::Type::Bot      then "bot"
        when Tartan::IR::Type::Top      then "top"
        when Tartan::IR::Type::NilTy    then "nil"
        when Tartan::IR::Type::BoolTy   then "bool"
        when Tartan::IR::Type::IntTy    then "int"
        when Tartan::IR::Type::FloatTy  then "float"
        when Tartan::IR::Type::StringTy then "string"
        when Tartan::IR::Type::SymbolTy then "symbol"
        when Tartan::IR::Type::SelfTy   then "self"
        else                                 "unknown"
        end
      end

      private def nominal_label(type : Tartan::IR::Type::Nominal) : String
        return type.name if type.args.empty?
        "#{type.name}[#{type.args.map { |arg| type_label(arg) }.join(", ")}]"
      end

      private def union_label(members : Array(Tartan::IR::Type), separator : String) : String
        labels = members.map { |member| type_label(member) }
        labels.sort!
        labels.join(separator)
      end

      private def write_method(lines : Array(String), method : Tartan::IR::Method) : Nil
        params = method.params.map { |param| "#{param.name}:#{type_label(param.type)}" }.join(", ")
        lines << "method #{method.symbol} params=[#{params}] return=#{type_label(method.return_type)} inferred=#{type_label(method.inferred_return_type)}"
        write_expr(lines, method.body, 1)
      end

      private def write_expr(lines : Array(String), expr : Tartan::IR::Expr, indent : Int32) : Nil
        pad = "  " * indent
        case expr
        when Tartan::IR::Literal
          lines << "#{pad}lit #{expr.value.inspect}:#{type_label(expr.static_type)}"
        when Tartan::IR::Var
          lines << "#{pad}var #{expr.name}:#{type_label(expr.static_type)}"
        when Tartan::IR::Assign then write_assign(lines, expr, indent)
        when Tartan::IR::Branch then write_branch(lines, expr, indent)
        when Tartan::IR::Call   then write_call(lines, expr, indent)
        when Tartan::IR::Return then write_wrapped(lines, "return", expr.value, indent)
        when Tartan::IR::Seq    then write_seq(lines, expr, indent)
        when Tartan::IR::Rescue then write_rescue(lines, expr, indent)
        when Tartan::IR::Loop   then write_loop(lines, expr, indent)
        else                         write_leaf(lines, expr, indent)
        end
      end

      private def write_assign(lines : Array(String), expr : Tartan::IR::Assign, indent : Int32) : Nil
        lines << "#{"  " * indent}assign #{expr.name}"
        write_expr(lines, expr.value, indent + 1)
      end

      private def write_wrapped(lines : Array(String), label : String, value : Tartan::IR::Expr, indent : Int32) : Nil
        lines << "#{"  " * indent}#{label}"
        write_expr(lines, value, indent + 1)
      end

      private def write_branch(lines : Array(String), expr : Tartan::IR::Branch, indent : Int32) : Nil
        pad = "  " * indent
        test = expr.test_type.try { |value| type_label(value) } || "-"
        lines << "#{pad}branch #{expr.predicate.to_s.downcase} test=#{test}"
        lines << "#{pad}  subject"
        write_expr(lines, expr.subject, indent + 2)
        lines << "#{pad}  then"
        write_expr(lines, expr.then_branch, indent + 2)
        lines << "#{pad}  else"
        write_expr(lines, expr.else_branch, indent + 2)
      end

      private def write_call(lines : Array(String), expr : Tartan::IR::Call, indent : Int32) : Nil
        pad = "  " * indent
        lines << "#{pad}call #{expr.callee} -> #{type_label(expr.return_type)}"
        expr.args.each do |arg|
          lines << "#{pad}  arg"
          write_expr(lines, arg, indent + 2)
        end
      end

      private def write_seq(lines : Array(String), expr : Tartan::IR::Seq, indent : Int32) : Nil
        lines << "#{"  " * indent}seq"
        expr.exprs.each { |item| write_expr(lines, item, indent + 1) }
      end

      private def write_rescue(lines : Array(String), expr : Tartan::IR::Rescue, indent : Int32) : Nil
        pad = "  " * indent
        exception = expr.exception_type.try { |value| type_label(value) } || "-"
        lines << "#{pad}rescue var=#{expr.rescue_var || "-"} exception=#{exception}"
        lines << "#{pad}  body"
        write_expr(lines, expr.body, indent + 2)
        lines << "#{pad}  handler"
        write_expr(lines, expr.rescue_body, indent + 2)
      end

      private def write_loop(lines : Array(String), expr : Tartan::IR::Loop, indent : Int32) : Nil
        pad = "  " * indent
        lines << "#{pad}loop"
        lines << "#{pad}  condition"
        write_expr(lines, expr.condition, indent + 2)
        lines << "#{pad}  body"
        write_expr(lines, expr.body, indent + 2)
      end

      private def write_leaf(lines : Array(String), expr : Tartan::IR::Expr, indent : Int32) : Nil
        pad = "  " * indent
        case expr
        when Tartan::IR::Phi
          lines << "#{pad}phi #{expr.name}"
          expr.incoming.each { |value| write_expr(lines, value, indent + 1) }
        when Tartan::IR::EqLiteral
          write_wrapped(lines, "eq #{expr.literal.inspect}", expr.subject, indent)
        when Tartan::IR::RespondsTo
          write_wrapped(lines, "responds_to #{expr.method_name}", expr.subject, indent)
        when Tartan::IR::Raise
          write_wrapped(lines, "raise", expr.value, indent)
        else
          write_state(lines, expr, indent)
        end
      end

      private def write_state(lines : Array(String), expr : Tartan::IR::Expr, indent : Int32) : Nil
        pad = "  " * indent
        case expr
        when Tartan::IR::IvarRead
          lines << "#{pad}ivar_read #{expr.name}:#{type_label(expr.static_type)}"
        when Tartan::IR::IvarWrite
          write_wrapped(lines, "ivar_write #{expr.name}", expr.value, indent)
        when Tartan::IR::GlobalRead
          lines << "#{pad}global_read #{expr.name}:#{type_label(expr.static_type)}"
        when Tartan::IR::GlobalWrite
          write_wrapped(lines, "global_write #{expr.name}", expr.value, indent)
        when Tartan::IR::ConstantRead
          lines << "#{pad}constant_read #{expr.name}:#{type_label(expr.static_type)}"
        else
          lines << "#{pad}unknown #{expr.class}"
        end
      end
    end
  end
end
