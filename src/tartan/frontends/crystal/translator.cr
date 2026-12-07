require "../../ir"

require "./nodes"
require "./symbol_table"
require "./unsupported"

module Tartan
  module Frontends
    module Crystal
      # Turns a neutral method node into IR.
      #
      # The translator tracks the type of every local, because the IR has no
      # inference of its own.  A local without a known type is a frontend bug.
      class Translator
        ARITHMETIC = %w[+ - * / // % **]
        COMPARISON = %w[< <= > >= == !=]

        def initialize(@table : SymbolTable, @file : String)
          @locals = Hash(String, IR::Type).new
          @cutoffs = [] of IR::CutoffEvent
          @parameters = [] of IR::Parameter
          @symbol = ""
        end

        getter cutoffs : Array(IR::CutoffEvent)

        def translate(node : DefNode) : IR::Method
          @symbol = node.name
          problem = node.problem
          raise_problem(problem) if problem
          body = node.body
          raise abstract_method(node) unless body
          bind_params(node)
          expr = translate_expr(body)
          declared = node.return_type || expr.static_type.normalize
          IR::Method.new(node.name, @parameters, declared, expr, nil, node.span)
        end

        private def abstract_method(node : DefNode) : Unsupported
          Unsupported.new(
            IR::CutoffReason::UnsupportedSyntax,
            "abstract method without body: #{node.name}",
            node.span,
          )
        end

        private def raise_problem(node : UnsupportedNode) : Nil
          raise Unsupported.new(node.reason, node.detail, node.span)
        end

        private def bind_params(node : DefNode) : Nil
          node.params.each do |param|
            type = param.type
            raise missing_contract(param) unless type
            @locals[param.name] = type
            @parameters << IR::Parameter.new(param.name, type)
          end
        end

        private def missing_contract(param : ParamNode) : Unsupported
          Unsupported.new(
            IR::CutoffReason::MissingContract,
            "parameter #{param.name} needs a declared type",
            param.span,
          )
        end

        private def translate_expr(node : Node) : IR::Expr
          case node
          when SeqNode    then translate_seq(node)
          when IfNode     then translate_if(node)
          when IsANode    then translate_test(node)
          when AssignNode then translate_assign(node)
          when CallNode   then translate_call(node)
          else                 translate_leaf(node)
          end
        end

        private def translate_leaf(node : Node) : IR::Expr
          case node
          when VarNode         then translate_var(node)
          when LitNode         then IR::Literal.new(node.value).with_span(node.span)
          when ReturnNode      then IR::Return.new(translate_expr(node.value)).with_span(node.span)
          when NopNode         then IR::Literal.new(nil).with_span(node.span)
          when UnsupportedNode then raise_problem(node)
          else                      raise unsupported_expression(node)
          end
        end

        private def unsupported_expression(node : Node) : Unsupported
          Unsupported.new(
            IR::CutoffReason::UnsupportedSyntax,
            "unsupported expression: #{node.class}",
            node.span,
          )
        end

        private def translate_seq(node : SeqNode) : IR::Expr
          exprs = node.nodes.map { |child| translate_expr(child) }
          IR::Seq.new(exprs).with_span(node.span)
        end

        private def translate_if(node : IfNode) : IR::Expr
          condition = node.cond
          raise non_test_condition(node) unless condition.is_a?(IsANode)
          subject = translate_expr(condition.subject)
          saved = @locals.dup
          narrow(condition, negated: false)
          then_branch = translate_expr(node.then_node)
          @locals = saved.dup
          narrow(condition, negated: true)
          else_node = node.else_node
          else_branch = else_node ? translate_expr(else_node) : IR::Literal.new(nil)
          @locals = saved
          IR::Branch.new(
            predicate(condition),
            subject,
            then_branch,
            else_branch,
            condition.type,
          ).with_span(node.span)
        end

        private def non_test_condition(node : IfNode) : Unsupported
          Unsupported.new(
            IR::CutoffReason::UnsupportedSyntax,
            "only is_a? and nil? conditions are supported",
            node.span,
          )
        end

        # Refines the type of the tested local inside a branch.  The runtime
        # test guarantees the type, so the refinement is sound; assignments
        # made inside a branch are rolled back because they may not run.
        private def narrow(condition : IsANode, negated : Bool) : Nil
          subject = condition.subject
          return unless subject.is_a?(VarNode)
          current = @locals[subject.name]?
          return unless current
          @locals[subject.name] = negated ? without(current, condition.type) : condition.type
        end

        private def without(type : IR::Type, removed : IR::Type) : IR::Type
          return type unless type.is_a?(IR::Type::Union)
          kept = type.members.reject { |member| member.normalize == removed.normalize }
          kept.empty? ? type : IR::Type::Union.new(kept).normalize
        end

        private def predicate(node : IsANode) : IR::Predicate
          node.nil_check? ? IR::Predicate::IsNil : IR::Predicate::IsA
        end

        # An `is_a?` outside a conditional is a boolean value, so it becomes a
        # branch that yields a literal on each side.
        private def translate_test(node : IsANode) : IR::Expr
          IR::Branch.new(
            predicate(node),
            translate_expr(node.subject),
            IR::Literal.new(true),
            IR::Literal.new(false),
            node.type,
          ).with_span(node.span)
        end

        private def translate_assign(node : AssignNode) : IR::Expr
          value = translate_expr(node.value)
          @locals[node.name] = value.static_type.normalize
          IR::Assign.new(node.name, value).with_span(node.span)
        end

        private def translate_var(node : VarNode) : IR::Expr
          type = @locals[node.name]?
          raise unknown_local(node) unless type
          IR::Var.new(node.name, type.normalize).with_span(node.span)
        end

        # An unknown local means the translator lost track of a binding it was
        # supposed to record.  That is a frontend bug, not a cutoff.
        private def unknown_local(node : VarNode) : InternalError
          InternalError.new("unknown local variable: #{node.name}", node.span)
        end

        private def translate_call(node : CallNode) : IR::Expr
          receiver = node.receiver.try { |child| translate_expr(child) }
          args = node.args.map { |arg| translate_expr(arg) }
          IR::Call.new(
            callee(node, receiver),
            args,
            call_return_type(node, receiver),
            purity(node, receiver),
          ).with_span(node.span)
        end

        private def callee(node : CallNode, receiver : IR::Expr?) : String
          return node.name unless receiver
          "#{label(receiver.static_type.normalize)}##{node.name}"
        end

        private def call_return_type(node : CallNode, receiver : IR::Expr?) : IR::Type
          if receiver
            builtin = builtin_return(receiver.static_type.normalize, node.name)
            return builtin if builtin
          else
            signature = @table.lookup(node.name, node.args.size)
            return signature.return_type if signature
          end
          cutoff(node, receiver)
          IR::Type::Top.new
        end

        # A receiver of type `Top` means the call target was never resolved, so
        # the cause is dynamic dispatch.  Otherwise the contract is missing.
        private def cutoff(node : CallNode, receiver : IR::Expr?) : Nil
          reason = if receiver && receiver.static_type.normalize.is_a?(IR::Type::Top)
                     IR::CutoffReason::DynamicDispatch
                   else
                     IR::CutoffReason::MissingContract
                   end
          @cutoffs << IR::CutoffEvent.new(reason, @symbol, "cannot determine the return type of #{node.name}", node.span)
        end

        private def purity(node : CallNode, receiver : IR::Expr?) : IR::Purity
          return IR::Purity::Pure if receiver && builtin_return(receiver.static_type.normalize, node.name)
          return IR::Purity::Stateful unless receiver
          IR::Purity::Opaque
        end

        private def label(type : IR::Type) : String
          case type
          when IR::Type::IntTy    then "Int32"
          when IR::Type::FloatTy  then "Float64"
          when IR::Type::StringTy then "String"
          when IR::Type::BoolTy   then "Bool"
          when IR::Type::NilTy    then "Nil"
          when IR::Type::SymbolTy then "Symbol"
          else                         type.to_lean
          end
        end

        private def builtin_return(type : IR::Type, name : String) : IR::Type?
          case type
          when IR::Type::IntTy    then int_return(name)
          when IR::Type::FloatTy  then float_return(name)
          when IR::Type::StringTy then string_return(name)
          when IR::Type::BoolTy   then bool_return(name)
          when IR::Type::Nominal  then nominal_return(type, name)
          when IR::Type::Union    then union_return(type, name)
          end
        end

        private def int_return(name : String) : IR::Type?
          return IR::Type::IntTy.new if ARITHMETIC.includes?(name)
          return IR::Type::BoolTy.new if COMPARISON.includes?(name)
          case name
          when "to_s"                   then IR::Type::StringTy.new
          when "to_f"                   then IR::Type::FloatTy.new
          when "abs", "succ", "pred"    then IR::Type::IntTy.new
          when "zero?", "even?", "odd?" then IR::Type::BoolTy.new
          end
        end

        private def float_return(name : String) : IR::Type?
          return IR::Type::FloatTy.new if ARITHMETIC.includes?(name)
          return IR::Type::BoolTy.new if COMPARISON.includes?(name)
          case name
          when "to_s"                 then IR::Type::StringTy.new
          when "to_i"                 then IR::Type::IntTy.new
          when "abs", "floor", "ceil" then IR::Type::FloatTy.new
          end
        end

        private def string_return(name : String) : IR::Type?
          return IR::Type::BoolTy.new if COMPARISON.includes?(name)
          case name
          when "+"                                                 then IR::Type::StringTy.new
          when "size", "bytesize", "count"                         then IR::Type::IntTy.new
          when "empty?", "includes?", "starts_with?", "ends_with?" then IR::Type::BoolTy.new
          when "upcase", "downcase", "strip", "reverse"            then IR::Type::StringTy.new
          end
        end

        private def bool_return(name : String) : IR::Type?
          IR::Type::BoolTy.new if %w[& | ^ !].includes?(name)
        end

        private def nominal_return(type : IR::Type::Nominal, name : String) : IR::Type?
          case type.name
          when "Array"
            array_return(type, name)
          when "Hash"
            case name
            when "size"           then IR::Type::IntTy.new
            when "empty?", "key?" then IR::Type::BoolTy.new
            end
          end
        end

        private def array_return(type : IR::Type::Nominal, name : String) : IR::Type?
          element = type.args.first? || IR::Type::Top.new
          case name
          when "size"          then IR::Type::IntTy.new
          when "empty?"        then IR::Type::BoolTy.new
          when "first", "last" then IR::Type::Union.new([element, IR::Type::NilTy.new])
          end
        end

        # A union resolves only when every member agrees on the result type.
        private def union_return(type : IR::Type::Union, name : String) : IR::Type?
          results = type.members.compact_map { |member| builtin_return(member, name) }
          return if results.size != type.members.size
          distinct = results.map(&.to_lean)
          distinct.uniq!
          distinct.size == 1 ? results.first : nil
        end
      end
    end
  end
end
