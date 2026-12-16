require "compiler/crystal/syntax"

require "../syntax/unsupported"
require "../syntax/nodes"

module Tartan
  module Frontends
    module Crystal
      # The only place that names the Crystal compiler API.
      #
      # `parse` returns a neutral tree of `Node` values, so a compiler upgrade
      # touches this file and nothing else.  A construct outside the supported
      # subset becomes an `UnsupportedNode` carrying a cutoff reason and the
      # span of the offending node, so it costs one method rather than the file.
      module Adapter
        extend self

        INTEGER_TYPES = %w[Int8 Int16 Int32 Int64 UInt8 UInt16 UInt32 UInt64]
        FLOAT_TYPES   = %w[Float32 Float64]
        PRIMITIVES    = {
          "Nil"    => IR::Type::NilTy.new,
          "Bool"   => IR::Type::BoolTy.new,
          "String" => IR::Type::StringTy.new,
          "Symbol" => IR::Type::SymbolTy.new,
        }

        def parse(source : String, file : String) : Node
          tree = ::Crystal::Parser.parse(source)
          convert(tree, file)
        rescue ex : ::Crystal::SyntaxException
          raise ParseError.new(ex.message || "syntax error in #{file}")
        end

        private def convert(node : ::Crystal::ASTNode, file : String) : Node
          span = span_of(node, file)
          dispatch(node, file, span)
        rescue ex : Unsupported
          unsupported_node(ex, span_of(node, file))
        end

        private def dispatch(node : ::Crystal::ASTNode, file : String, span : IR::SourceSpan?) : Node
          handled = mechanical(node, file, span)
          return handled if handled
          case node
          when ::Crystal::Expressions
            convert_sequence(node, file, span)
          when ::Crystal::ModuleDef, ::Crystal::ClassDef
            convert_scope(node, file, span)
          when ::Crystal::Def
            convert_def(node, file, span)
          when ::Crystal::If
            IfNode.new(convert(node.cond, file), convert(node.then, file), optional(node.else, file), span)
          when ::Crystal::IsA
            IsANode.new(convert(node.obj, file), test_type(node, span), node.nil_check?, span)
          when ::Crystal::Assign
            convert_assign(node, file, span)
          when ::Crystal::Call
            convert_call(node, file, span)
          else
            convert_leaf(node, file, span)
          end
        end

        # Nodes with no runtime value of their own: visibility wraps the
        # expression it modifies, requires and annotations yield nothing, and
        # C bindings describe foreign functions rather than Crystal methods.
        private def mechanical(node : ::Crystal::ASTNode, file : String, span : IR::SourceSpan?) : Node?
          case node
          when ::Crystal::VisibilityModifier
            convert(node.exp, file)
          when ::Crystal::Require, ::Crystal::LibDef, ::Crystal::FunDef,
               ::Crystal::ExternalVar, ::Crystal::Annotation
            NopNode.new(span)
          end
        end

        private def convert_scope(
          node : ::Crystal::ModuleDef | ::Crystal::ClassDef,
          file : String,
          span : IR::SourceSpan?,
        ) : Node
          body = optional(node.body, file)
          return ModuleNode.new(node.name.to_s, body, span) if node.is_a?(::Crystal::ModuleDef)
          ClassNode.new(node.name.to_s, body, span)
        end

        private def convert_leaf(node : ::Crystal::ASTNode, file : String, span : IR::SourceSpan?) : Node
          case node
          when ::Crystal::Var
            var_node(node, span)
          when ::Crystal::NumberLiteral
            LitNode.new(number_value(node, span), span)
          when ::Crystal::StringLiteral
            LitNode.new(node.value, span)
          when ::Crystal::BoolLiteral
            LitNode.new(node.value, span)
          when ::Crystal::SymbolLiteral
            LitNode.new(IR::SymbolLiteral.new(node.value), span)
          when ::Crystal::NilLiteral
            LitNode.new(nil, span)
          when ::Crystal::Return
            ReturnNode.new(optional(node.exp, file) || NopNode.new(span), span)
          when ::Crystal::Nop
            NopNode.new(span)
          else
            raise Unsupported.new(reason_for(node), "unsupported construct: #{node.class}", span)
          end
        end

        private def var_node(node : ::Crystal::Var, span : IR::SourceSpan?) : Node
          raise Unsupported.new(IR::CutoffReason::UnsupportedSyntax, "self is not supported", span) if node.name == "self"
          VarNode.new(node.name, span)
        end

        # Classifies a construct that has no IR shape yet.  The reason set is
        # closed: a site that needs a seventh reason means the taxonomy is wrong.
        private def reason_for(node : ::Crystal::ASTNode) : IR::CutoffReason
          case node
          when ::Crystal::Macro, ::Crystal::MacroExpression, ::Crystal::MacroFor,
               ::Crystal::MacroIf, ::Crystal::MacroLiteral, ::Crystal::MacroVar
            IR::CutoffReason::Metaprogramming
          when ::Crystal::Require, ::Crystal::LibDef, ::Crystal::FunDef, ::Crystal::ExternalVar
            IR::CutoffReason::ExternalDependency
          when ::Crystal::Include, ::Crystal::Extend, ::Crystal::TypeDef
            IR::CutoffReason::DynamicDispatch
          else
            IR::CutoffReason::UnsupportedSyntax
          end
        end

        private def test_type(node : ::Crystal::IsA, span : IR::SourceSpan?) : IR::Type
          return IR::Type::NilTy.new if node.nil_check?
          type_of(node.const, span)
        end

        private def convert_sequence(node : ::Crystal::Expressions, file : String, span : IR::SourceSpan?) : Node
          nodes = node.expressions.map { |child| convert(child, file) }
          nodes.size == 1 ? nodes.first : SeqNode.new(nodes, span)
        end

        private def convert_def(node : ::Crystal::Def, file : String, span : IR::SourceSpan?) : DefNode
          params = [] of ParamNode
          return_type = nil
          problem = signature_problem(node, params, file, span)
          begin
            return_type = node.return_type.try { |type| type_of(type, span) } unless problem
          rescue ex : Unsupported
            problem = unsupported_node(ex, span)
          end
          # An abstract def has no implementation; `Nop` here is not a nil literal.
          body = node.abstract? ? nil : optional(node.body, file)
          problem ||= declaration_problem(node, body, return_type, span)
          DefNode.new(node.name, params, return_type, body, span, problem, !node.receiver.nil?)
        end

        # An empty body with a declared non-`Nil` return type is a method the
        # compiler implements itself (`def crystal_type_id : Int32` inside
        # `struct Object`, and the pseudo-methods in `docs_pseudo_methods.cr`).
        # Its body is not in the source, so reading the empty body as `nil`
        # would refute a declaration instead of admitting it was never checked.
        private def declaration_problem(
          node : ::Crystal::Def,
          body : Node?,
          return_type : IR::Type?,
          span : IR::SourceSpan?,
        ) : UnsupportedNode?
          return if node.abstract? || !body.is_a?(NopNode)
          declared = return_type
          return if declared.nil? || declared.is_a?(IR::Type::NilTy)

          UnsupportedNode.new(IR::CutoffReason::UnsupportedSyntax, "a method declared without a body is not modelled", span)
        end

        # Collects the parameters and reports the first problem that makes the
        # whole method untranslatable.  The method still becomes a cutoff.
        private def signature_problem(
          node : ::Crystal::Def,
          params : Array(ParamNode),
          file : String,
          span : IR::SourceSpan?,
        ) : UnsupportedNode?
          if node.name == "method_missing"
            return UnsupportedNode.new(IR::CutoffReason::Metaprogramming, "method_missing is metaprogramming", span)
          end
          node.args.each { |arg| params << convert_arg(arg, file) }
          nil
        rescue ex : Unsupported
          unsupported_node(ex, span)
        end

        private def convert_arg(arg : ::Crystal::Arg, file : String) : ParamNode
          if arg.default_value
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "default parameter values are not supported: #{arg.name}",
              span_of(arg, file),
            )
          end
          type = arg.restriction.try { |restriction| type_of(restriction, span_of(arg, file)) }
          ParamNode.new(arg.name, type, span_of(arg, file))
        end

        private def convert_assign(node : ::Crystal::Assign, file : String, span : IR::SourceSpan?) : Node
          target = node.target
          unless target.is_a?(::Crystal::Var)
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "unsupported assignment target: #{target.class}",
              span,
            )
          end
          AssignNode.new(target.name, convert(node.value, file), span)
        end

        private def convert_call(node : ::Crystal::Call, file : String, span : IR::SourceSpan?) : Node
          if node.block
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "blocks are not supported: #{node.name}",
              span,
            )
          end
          receiver = node.obj.try { |obj| convert(obj, file) }
          args = node.args.map { |arg| convert(arg, file) }
          CallNode.new(receiver, node.name, args, nil, span)
        end

        private def optional(node : ::Crystal::ASTNode?, file : String) : Node?
          node.try { |child| convert(child, file) }
        end

        private def number_value(node : ::Crystal::NumberLiteral, span : IR::SourceSpan?) : IR::LiteralValue
          case node.kind.to_s
          when "f32", "f64"
            node.value.to_f64
          when "i32"
            node.value.to_i32
          when "i64"
            node.value.to_i64
          else
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "unsupported number literal: #{node.value}_#{node.kind}",
              span,
            )
          end
        end

        # Maps type syntax onto the IR type algebra.  A type outside the
        # algebra is a cutoff rather than an approximation.
        private def type_of(node : ::Crystal::ASTNode, span : IR::SourceSpan?) : IR::Type
          case node
          when ::Crystal::Path
            path_type(node)
          when ::Crystal::Union
            IR::Type::Union.new(node.types.map { |member| type_of(member, span) })
          when ::Crystal::Generic
            IR::Type::Nominal.new(node.name.to_s, node.type_vars.map { |arg| type_of(arg, span) })
          else
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "unsupported type syntax: #{node.class}",
              span,
            )
          end
        end

        private def unsupported_node(ex : Unsupported, span : IR::SourceSpan?) : UnsupportedNode
          UnsupportedNode.new(ex.reason, ex.detail, ex.span || span)
        end

        private def path_type(node : ::Crystal::Path) : IR::Type
          name = node.names.last
          return IR::Type::IntTy.new if INTEGER_TYPES.includes?(name)
          return IR::Type::FloatTy.new if FLOAT_TYPES.includes?(name)
          PRIMITIVES[name]? || IR::Type::Nominal.new(name)
        end

        private def span_of(node : ::Crystal::ASTNode, file : String) : IR::SourceSpan?
          start = node.location
          return unless start
          finish = node.end_location || start
          if finish.line_number < start.line_number ||
             (finish.line_number == start.line_number && finish.column_number < start.column_number)
            finish = start
          end
          IR::SourceSpan.new(
            file,
            start.line_number,
            start.column_number,
            finish.line_number,
            finish.column_number,
          )
        rescue ArgumentError
          nil
        end
      end
    end
  end
end
