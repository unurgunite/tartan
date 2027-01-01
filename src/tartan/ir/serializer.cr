require "json"
require "digest/sha256"
require "./type"
require "./span"
require "./purity"
require "./expr"
require "./method"

module Tartan
  module IR
    # Canonical JSON encoding for the IR.  Field order is fixed and there is no
    # insignificant whitespace, so equal IR values produce byte-identical JSON.
    # The namespace is named `Serializer` to avoid clashing with `JSON`.
    module Serializer
      extend self

      def dump_method(method : Method) : String
        String.build do |io|
          JSON.build(io) do |json|
            json.object do
              json.field "name", method.name
              write_owner(json, method)
              json.field "id", method_id(method)
              write_method_fields(json, method)
            end
          end
        end
      end

      def method_payload(method : Method) : String
        String.build do |io|
          JSON.build(io) do |json|
            json.object do
              json.field "name", method.name
              write_owner(json, method)
              write_method_fields(json, method)
            end
          end
        end
      end

      def method_id(method : Method) : String
        Digest::SHA256.hexdigest(method_payload(method))
      end

      # The parameter, declared and inferred return types a client needs to turn
      # a verification report into source-level annotations.  The daemon sends
      # this beside the report so a socket client never has to run `tartan ir`.
      # Structural payload of an expression without its source span, used to
      # compare two IR subtrees by shape.
      def expr_shape(expr : Expr) : String
        JSON.build do |json|
          json.object do
            json.field "kind", expr_kind(expr)
            write_expr_payload(json, expr)
          end
        end
      end

      def dump_types(method : Method) : String
        String.build do |io|
          JSON.build(io) do |json|
            json.object do
              json.field "params" do
                json.array do
                  method.params.each do |param|
                    json.object do
                      json.field "name", param.name
                      write_type_field(json, "type", param.type)
                    end
                  end
                end
              end
              write_type_field(json, "return_type", method.return_type)
              write_type_field(json, "inferred_return_type", method.inferred_return_type)
            end
          end
        end
      end

      def load_method(payload : String) : Method
        object = JSON.parse(payload)
        name = field(object, "name").as_s
        params = field(object, "params").as_a.map do |param|
          Parameter.new(field(param, "name").as_s, parse_type(field(param, "type")))
        end
        return_type = parse_type(field(object, "return_type"))
        body = parse_expr(field(object, "body"))
        purity = object["purity"]?.try { |value| Purity.from_json_token(value.as_s) }
        span = object["span"]?.try { |value| parse_span(value) }
        hypotheses = object["hypotheses"]?.try { |value| parse_hypotheses(value) } || [] of Hypothesis
        owner = object["owner"]?.try(&.as_s)
        class_method = object["class_method"]?.try(&.as_bool) || false
        method = Method.new(name, params, return_type, body, purity, span, hypotheses, owner, class_method)

        if id = object["id"]?
          unless id.as_s == method_id(method)
            raise ArgumentError.new("method id does not match canonical payload")
          end
        end

        method
      end

      private def write_method_fields(json : JSON::Builder, method : Method) : Nil
        json.field "params" do
          json.array do
            method.params.each do |param|
              json.object do
                json.field "name", param.name
                write_type_field(json, "type", param.type)
              end
            end
          end
        end
        write_type_field(json, "return_type", method.return_type)
        write_expr_field(json, "body", method.body)
        json.field "purity", method.purity.to_json_token
        json.field "hypotheses" do
          json.array do
            method.hypotheses.each { |hypothesis| write_hypothesis(json, hypothesis) }
          end
        end
        write_span_field(json, method.span)
      end

      # `class_method` is written whenever `owner` is, so the payload stays
      # canonical: a method without an owner has neither field.
      private def write_owner(json : JSON::Builder, method : Method) : Nil
        owner = method.owner
        return unless owner
        json.field "owner", owner
        json.field "class_method", method.class_method?
      end

      private def write_hypothesis(json : JSON::Builder, hypothesis : Hypothesis) : Nil
        json.object do
          json.field "provider", hypothesis.provider
          json.field "symbol", hypothesis.symbol
          json.field "contract", hypothesis.contract
          json.field "lean_prop", hypothesis.lean_prop
          json.field "id", hypothesis.id
        end
      end

      private def parse_hypotheses(value : JSON::Any) : Array(Hypothesis)
        value.as_a.map do |item|
          Hypothesis.new(
            field(item, "provider").as_s,
            field(item, "symbol").as_s,
            field(item, "contract").as_s,
            field(item, "lean_prop").as_s,
          )
        end
      end

      private def write_type(json : JSON::Builder, type : Type) : Nil
        json.object do
          json.field "kind", type_kind(type)
          write_type_payload(json, type)
        end
      end

      private def type_kind(type : Type) : String
        primitive_type_kind(type) || compound_type_kind(type)
      end

      private def primitive_type_kind(type : Type) : String?
        case type
        when Type::Bot
          "bot"
        when Type::Top
          "top"
        when Type::NilTy
          "nil"
        when Type::BoolTy
          "bool"
        when Type::IntTy
          "int"
        when Type::FloatTy
          "float"
        when Type::StringTy
          "string"
        when Type::SymbolTy
          "symbol"
        end
      end

      private def compound_type_kind(type : Type) : String
        case type
        when Type::Nominal
          "nominal"
        when Type::Union
          "union"
        when Type::Intersection
          "inter"
        when Type::Tuple
          "tuple"
        when Type::Proc
          "proc"
        else
          raise ArgumentError.new("unsupported type: #{type.class}")
        end
      end

      private def write_type_payload(json : JSON::Builder, type : Type) : Nil
        case type
        when Type::Nominal
          json.field "name", type.name
          write_type_list(json, "args", type.args)
        when Type::Union
          write_type_list(json, "members", type.members)
        when Type::Intersection
          write_type_list(json, "members", type.members)
        when Type::Tuple
          write_type_list(json, "elems", type.elems)
        when Type::Proc
          write_type_list(json, "params", type.params)
          write_type_field(json, "ret", type.ret)
        end
      end

      private def write_type_list(json : JSON::Builder, key : String, types : Array(Type)) : Nil
        json.field key do
          json.array do
            types.each { |type| write_type(json, type) }
          end
        end
      end

      private def write_expr(json : JSON::Builder, expr : Expr) : Nil
        json.object do
          json.field "kind", expr_kind(expr)
          write_expr_payload(json, expr)
          write_span_field(json, expr.span)
        end
      end

      private def expr_kind(expr : Expr) : String
        basic_expr_kind(expr) ||
          control_expr_kind(expr) ||
          extended_expr_kind(expr) ||
          state_expr_kind(expr) ||
          raise ArgumentError.new("unsupported expression: #{expr.class}")
      end

      private def basic_expr_kind(expr : Expr) : String?
        case expr
        when Literal
          "literal"
        when Var
          "var"
        when Assign
          "assign"
        end
      end

      private def control_expr_kind(expr : Expr) : String?
        case expr
        when Branch
          "branch"
        when Call
          "call"
        when Return
          "return"
        when Seq
          "seq"
        end
      end

      private def extended_expr_kind(expr : Expr) : String?
        case expr
        when Phi
          "phi"
        when EqLiteral
          "eq_literal"
        when RespondsTo
          "responds_to"
        end
      end

      private def state_expr_kind(expr : Expr) : String?
        case expr
        when IvarRead
          "ivar_read"
        when IvarWrite
          "ivar_write"
        when GlobalRead
          "global_read"
        when GlobalWrite
          "global_write"
        when ConstantRead
          "constant_read"
        when Raise
          "raise"
        when Rescue
          "rescue"
        when Loop
          "loop"
        end
      end

      private def write_expr_payload(json : JSON::Builder, expr : Expr) : Nil
        case expr
        when Literal, Var, Assign
          write_basic_expr(json, expr)
        when Branch, Call, Return, Seq
          write_control_expr(json, expr)
        when Phi, EqLiteral, RespondsTo
          write_extended_expr(json, expr)
        when IvarRead, IvarWrite, GlobalRead, GlobalWrite, ConstantRead, Raise, Rescue, Loop
          write_state_expr(json, expr)
        end
      end

      private def write_basic_expr(json : JSON::Builder, expr : Expr) : Nil
        case expr
        when Literal
          write_literal_field(json, expr.value)
          write_type_field(json, "static_type", expr.static_type)
        when Var
          json.field "name", expr.name
          write_type_field(json, "static_type", expr.static_type)
        when Assign
          json.field "name", expr.name
          write_expr_field(json, "value", expr.value)
        end
      end

      private def write_control_expr(json : JSON::Builder, expr : Expr) : Nil
        case expr
        when Branch
          write_branch_expr(json, expr)
        when Call
          json.field "callee", expr.callee
          write_expr_list(json, "args", expr.args)
          write_type_field(json, "return_type", expr.return_type)
          json.field "purity", expr.purity.to_json_token
        when Return
          write_expr_field(json, "value", expr.value)
        when Seq
          write_expr_list(json, "exprs", expr.exprs)
        end
      end

      private def write_branch_expr(json : JSON::Builder, expr : Branch) : Nil
        json.field "predicate", predicate_token(expr.predicate)
        write_expr_field(json, "subject", expr.subject)
        if test_type = expr.test_type
          write_type_field(json, "test_type", test_type)
        end
        write_expr_field(json, "then", expr.then_branch)
        write_expr_field(json, "else", expr.else_branch)
      end

      private def write_extended_expr(json : JSON::Builder, expr : Expr) : Nil
        case expr
        when Phi
          json.field "name", expr.name
          write_expr_list(json, "incoming", expr.incoming)
        when EqLiteral
          write_expr_field(json, "subject", expr.subject)
          write_literal_field(json, expr.literal, "literal")
        when RespondsTo
          write_expr_field(json, "subject", expr.subject)
          json.field "method_name", expr.method_name
        end
      end

      private def write_state_expr(json : JSON::Builder, expr : Expr) : Nil
        case expr
        when IvarRead, GlobalRead
          json.field "name", expr.name
          write_type_field(json, "static_type", expr.static_type)
        when IvarWrite, GlobalWrite
          json.field "name", expr.name
          write_expr_field(json, "value", expr.value)
        when ConstantRead
          json.field "name", expr.name
          write_type_field(json, "static_type", expr.static_type)
        when Raise
          write_expr_field(json, "value", expr.value)
        when Rescue
          write_rescue_expr(json, expr)
        when Loop
          write_expr_field(json, "condition", expr.condition)
          write_expr_field(json, "body", expr.body)
        end
      end

      private def write_rescue_expr(json : JSON::Builder, expr : Rescue) : Nil
        write_expr_field(json, "body", expr.body)
        write_expr_field(json, "rescue_body", expr.rescue_body)
        if exception_type = expr.exception_type
          write_type_field(json, "exception_type", exception_type)
        end
        if rescue_var = expr.rescue_var
          json.field "rescue_var", rescue_var
        end
        unless expr.caught.empty?
          json.field "caught" do
            json.array do
              expr.caught.each { |name| json.string name }
            end
          end
        end
        json.field "chained", true if expr.chained?
      end

      private def write_expr_field(json : JSON::Builder, key : String, expr : Expr) : Nil
        json.field key do
          write_expr(json, expr)
        end
      end

      private def write_expr_list(json : JSON::Builder, key : String, exprs : Array(Expr)) : Nil
        json.field key do
          json.array do
            exprs.each { |expr| write_expr(json, expr) }
          end
        end
      end

      private def write_type_field(json : JSON::Builder, key : String, type : Type) : Nil
        json.field key do
          write_type(json, type)
        end
      end

      private def write_literal_field(
        json : JSON::Builder,
        value : LiteralValue,
        key : String = "value",
      ) : Nil
        json.field key do
          write_literal(json, value)
        end
      end

      private def write_literal(json : JSON::Builder, value : LiteralValue) : Nil
        json.object do
          json.field "kind", literal_kind(value)
          write_literal_value(json, value)
        end
      end

      private def literal_kind(value : LiteralValue) : String
        case value
        when Nil
          "nil"
        when Bool
          "bool"
        when Int32, Int64
          "int"
        when Float64
          "float"
        when String
          "string"
        when Symbol, SymbolLiteral
          "symbol"
        else
          raise ArgumentError.new("unsupported literal: #{value.class}")
        end
      end

      private def write_literal_value(json : JSON::Builder, value : LiteralValue) : Nil
        case value
        when Nil
          # nil has no value field
        when Symbol, SymbolLiteral
          json.field "value", value.to_s
        else
          json.field "value", value
        end
      end

      private def write_span_field(json : JSON::Builder, span : SourceSpan?) : Nil
        return unless span
        json.field "span" do
          json.object do
            json.field "file", span.file
            json.field "start_line", span.start_line
            json.field "start_column", span.start_column
            json.field "end_line", span.end_line
            json.field "end_column", span.end_column
          end
        end
      end

      private def predicate_token(predicate : Predicate) : String
        case predicate
        when Predicate::IsA
          "is_a"
        when Predicate::IsNil
          "is_nil"
        when Predicate::Truthy
          "truthy"
        else
          raise ArgumentError.new("unknown predicate: #{predicate}")
        end
      end

      private def parse_predicate(token : String) : Predicate
        case token
        when "is_a"
          Predicate::IsA
        when "is_nil"
          Predicate::IsNil
        when "truthy"
          Predicate::Truthy
        else
          raise ArgumentError.new("unknown predicate: #{token}")
        end
      end

      private def parse_type(any : JSON::Any) : Type
        kind = field(any, "kind").as_s
        primitive = parse_primitive_type(kind)
        primitive || parse_compound_type(any, kind)
      end

      private def parse_primitive_type(kind : String) : Type?
        case kind
        when "bot"
          Type::Bot.new
        when "top"
          Type::Top.new
        when "nil"
          Type::NilTy.new
        when "bool"
          Type::BoolTy.new
        when "int"
          Type::IntTy.new
        when "float"
          Type::FloatTy.new
        when "string"
          Type::StringTy.new
        when "symbol"
          Type::SymbolTy.new
        end
      end

      private def parse_compound_type(any : JSON::Any, kind : String) : Type
        case kind
        when "nominal"
          Type::Nominal.new(
            field(any, "name").as_s,
            field(any, "args").as_a.map { |arg| parse_type(arg) },
          )
        when "union"
          Type::Union.new(field(any, "members").as_a.map { |member| parse_type(member) })
        when "inter"
          Type::Intersection.new(field(any, "members").as_a.map { |member| parse_type(member) })
        when "tuple"
          Type::Tuple.new(field(any, "elems").as_a.map { |elem| parse_type(elem) })
        when "proc"
          Type::Proc.new(
            field(any, "params").as_a.map { |param| parse_type(param) },
            parse_type(field(any, "ret")),
          )
        else
          raise ArgumentError.new("unknown type kind: #{kind}")
        end
      end

      private def parse_expr(any : JSON::Any) : Expr
        kind = field(any, "kind").as_s
        expr = parse_basic_expr(kind, any) ||
               parse_control_expr(kind, any) ||
               parse_extended_expr(kind, any) ||
               parse_state_expr(kind, any)
        raise ArgumentError.new("unknown expression kind: #{kind}") unless expr
        expr.with_span(any["span"]?.try { |value| parse_span(value) })
      end

      private def parse_basic_expr(kind : String, any : JSON::Any) : Expr?
        case kind
        when "literal"
          static_type = any["static_type"]?.try { |value| parse_type(value) }
          Literal.new(parse_literal(field(any, "value")), static_type)
        when "var"
          Var.new(field(any, "name").as_s, parse_type(field(any, "static_type")))
        when "assign"
          Assign.new(field(any, "name").as_s, parse_expr(field(any, "value")))
        end
      end

      private def parse_control_expr(kind : String, any : JSON::Any) : Expr?
        case kind
        when "branch"
          parse_branch_expr(any)
        when "call"
          Call.new(
            field(any, "callee").as_s,
            field(any, "args").as_a.map { |arg| parse_expr(arg) },
            parse_type(field(any, "return_type")),
            Purity.from_json_token(field(any, "purity").as_s),
          )
        when "return"
          Return.new(parse_expr(field(any, "value")))
        when "seq"
          Seq.new(field(any, "exprs").as_a.map { |item| parse_expr(item) })
        end
      end

      private def parse_branch_expr(any : JSON::Any) : Branch
        test_type = any["test_type"]?.try { |value| parse_type(value) }
        Branch.new(
          parse_predicate(field(any, "predicate").as_s),
          parse_expr(field(any, "subject")),
          parse_expr(field(any, "then")),
          parse_expr(field(any, "else")),
          test_type,
        )
      end

      private def parse_extended_expr(kind : String, any : JSON::Any) : Expr?
        case kind
        when "phi"
          Phi.new(
            field(any, "name").as_s,
            field(any, "incoming").as_a.map { |value| parse_expr(value) },
          )
        when "eq_literal"
          EqLiteral.new(
            parse_expr(field(any, "subject")),
            parse_literal(field(any, "literal")),
          )
        when "responds_to"
          RespondsTo.new(
            parse_expr(field(any, "subject")),
            field(any, "method_name").as_s,
          )
        end
      end

      # An instance variable and a global are both a named cell, so the stored
      # shape is the same and only the class differs.
      private def slot_read(kind : String, any : JSON::Any) : Expr
        name = field(any, "name").as_s
        type = parse_type(field(any, "static_type"))
        kind == "ivar_read" ? IvarRead.new(name, type) : GlobalRead.new(name, type)
      end

      private def slot_write(kind : String, any : JSON::Any) : Expr
        name = field(any, "name").as_s
        value = parse_expr(field(any, "value"))
        kind == "ivar_write" ? IvarWrite.new(name, value) : GlobalWrite.new(name, value)
      end

      private def parse_state_expr(kind : String, any : JSON::Any) : Expr?
        case kind
        when "ivar_read", "global_read"
          slot_read(kind, any)
        when "ivar_write", "global_write"
          slot_write(kind, any)
        when "constant_read"
          ConstantRead.new(field(any, "name").as_s, parse_type(field(any, "static_type")))
        when "raise"
          Raise.new(parse_expr(field(any, "value")))
        when "rescue"
          parse_rescue_expr(any)
        when "loop"
          Loop.new(
            parse_expr(field(any, "condition")),
            parse_expr(field(any, "body")),
          )
        end
      end

      private def parse_rescue_expr(any : JSON::Any) : Rescue
        exception_type = any["exception_type"]?.try { |value| parse_type(value) }
        rescue_var = any["rescue_var"]?.try(&.as_s)
        caught = [] of String
        if list = any["caught"]?.try(&.as_a?)
          list.each { |item| caught << item.as_s }
        end
        chained = any["chained"]?.try(&.as_bool?) || false
        Rescue.new(
          parse_expr(field(any, "body")),
          parse_expr(field(any, "rescue_body")),
          exception_type,
          rescue_var,
          caught,
          chained,
        )
      end

      private def parse_literal(any : JSON::Any) : LiteralValue
        case field(any, "kind").as_s
        when "nil"
          nil
        when "bool"
          field(any, "value").as_bool
        when "int"
          field(any, "value").as_i64
        when "float"
          field(any, "value").as_f
        when "string"
          field(any, "value").as_s
        when "symbol"
          SymbolLiteral.new(field(any, "value").as_s)
        else
          raise ArgumentError.new("unknown literal kind: #{field(any, "kind").as_s}")
        end
      end

      private def parse_span(any : JSON::Any) : SourceSpan
        SourceSpan.new(
          field(any, "file").as_s,
          field(any, "start_line").as_i,
          field(any, "start_column").as_i,
          field(any, "end_line").as_i,
          field(any, "end_column").as_i,
        )
      end

      private def field(any : JSON::Any, key : String) : JSON::Any
        any[key]? || raise ArgumentError.new("missing JSON field: #{key}")
      end
    end

    # Content-addressed method identity.  The id is derived from the canonical
    # payload without the id field, so it stays stable across process runs.
    struct Method
      def canonical_json : String
        Serializer.dump_method(self)
      end

      def id : String
        Serializer.method_id(self)
      end
    end
  end
end
