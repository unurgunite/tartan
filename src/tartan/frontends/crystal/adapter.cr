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

        # An alias declaration with the namespace it was written in, so its
        # value resolves relative to that namespace when expanded.
        private struct AliasDefinition
          getter value : ::Crystal::ASTNode
          getter namespace : Array(String)

          def initialize(@value : ::Crystal::ASTNode, @namespace : Array(String))
          end
        end

        # Type aliases visible to the file being translated, keyed by their
        # full namespace path.  An alias is normally declared in the file its
        # users require, so the table follows requires as well.
        @@aliases = {} of String => AliasDefinition
        @@ambiguous_aliases = Set(String).new
        @@declared_types = Set(String).new
        @@namespace = [] of String

        def parse(source : String, file : String) : Node
          tree = ::Crystal::Parser.parse(source)
          @@ambiguous_aliases = Set(String).new
          @@declared_types = Set(String).new
          @@namespace = [] of String
          @@aliases = collect_aliases(tree, file)
          convert(tree, file)
        rescue ex : ::Crystal::SyntaxException
          raise ParseError.new(ex.message || "syntax error in #{file}")
        end

        # Collects `alias` declarations from the file and from local files it
        # requires.  The table is assigned before `convert` runs, and convert
        # does no IO, so a translation never sees another translation's table.
        private def collect_aliases(tree : ::Crystal::ASTNode, file : String) : Hash(String, AliasDefinition)
          table = {} of String => AliasDefinition
          visited = Set(String).new
          visited.add(File.expand_path(file))
          collect_aliases_from(tree, file, table, visited)
          table
        end

        private def collect_aliases_from(
          tree : ::Crystal::ASTNode,
          file : String,
          table : Hash(String, AliasDefinition),
          visited : Set(String),
        ) : Nil
          collector = DeclarationsCollector.new
          tree.accept(collector)
          collector.types.each { |name| @@declared_types.add(name) }
          collector.aliases.each do |name, namespace, value|
            if @@ambiguous_aliases.includes?(name) || table.has_key?(name)
              @@ambiguous_aliases.add(name)
              table.delete(name)
            else
              table[name] = AliasDefinition.new(value, namespace)
            end
          end
          dir = File.dirname(File.expand_path(file))
          collector.requires.each do |required|
            collect_required_aliases(required, dir, table, visited)
          end
        end

        private def collect_required_aliases(
          required : String,
          dir : String,
          table : Hash(String, AliasDefinition),
          visited : Set(String),
        ) : Nil
          path = resolve_required_path(required, dir)
          return unless path
          return if visited.includes?(path)
          visited.add(path)
          tree = parse_required(path)
          collect_aliases_from(tree, path, table, visited) if tree
        end

        # Relative requires resolve against the requiring file.  A non-relative
        # require is searched from that directory outward and through the `lib`
        # and `src` directories of each ancestor; an absolute path is used as
        # spelled.
        private def resolve_required_path(required : String, dir : String) : String?
          if required.starts_with?("./") || required.starts_with?("../")
            return existing_required(File.expand_path(required, dir))
          end
          return existing_required(required) if Path[required].absolute?

          root = dir
          loop do
            [root, File.join(root, "lib"), File.join(root, "src")].each do |base|
              require_candidates(base, required).each do |candidate|
                path = existing_required(candidate)
                return path if path
              end
            end
            parent = File.dirname(root)
            break if parent == root
            root = parent
          end
          nil
        end

        # Crystal's lookup conventions for a search root: the path itself, a
        # same-named nested file, and the `shard/src` layouts.
        private def require_candidates(base : String, required : String) : Array(String)
          normalized = required.ends_with?(".cr") ? required[0...-3] : required
          path = File.join(base, normalized)
          candidates = [path]
          if slash = normalized.index('/')
            shard = normalized[0, slash]
            rest = normalized[slash + 1, normalized.size]
            shard_src = File.join(base, shard, "src")
            candidates << File.join(shard_src, rest)
            candidates << File.join(shard_src, shard, rest)
          else
            candidates << File.join(path, normalized)
            candidates << File.join(path, "src", normalized)
          end
          candidates
        end

        private def existing_required(path : String) : String?
          path = "#{path}.cr" unless path.ends_with?(".cr")
          expanded = File.expand_path(path)
          expanded if File.file?(expanded)
        end

        private def parse_required(path : String) : ::Crystal::ASTNode?
          ::Crystal::Parser.parse(File.read(path))
        rescue ::Crystal::SyntaxException
          nil
        end

        # Walks the parsed tree collecting alias values with their namespace
        # and the requires it sees.
        private class DeclarationsCollector < ::Crystal::Visitor
          getter aliases = [] of {String, Array(String), ::Crystal::ASTNode}
          getter requires = [] of String
          getter types = [] of String
          @namespace = [] of String
          @scopes = [] of Array(String)

          def visit(node : ::Crystal::ASTNode) : Bool
            true
          end

          def visit(node : ::Crystal::ModuleDef) : Bool
            @types << qualified(node.name)
            enter(node.name)
            true
          end

          def end_visit(node : ::Crystal::ModuleDef) : Nil
            @namespace = @scopes.pop
          end

          def visit(node : ::Crystal::ClassDef) : Bool
            @types << qualified(node.name)
            enter(node.name)
            true
          end

          def visit(node : ::Crystal::EnumDef) : Bool
            @types << qualified(node.name)
            true
          end

          def end_visit(node : ::Crystal::ClassDef) : Nil
            @namespace = @scopes.pop
          end

          def visit(node : ::Crystal::Alias) : Bool
            @aliases << {qualified(node.name), @namespace.dup, node.value}
            false
          end

          def visit(node : ::Crystal::Require) : Bool
            @requires << node.string
            false
          end

          private def enter(path : ::Crystal::Path) : Nil
            @scopes << @namespace.dup
            @namespace.clear if path.global?
            @namespace.concat(path.names)
          end

          private def qualified(path : ::Crystal::Path) : String
            names = path.global? ? path.names : @namespace + path.names
            names.join("::")
          end
        end

        private def convert(node : ::Crystal::ASTNode, file : String) : Node
          span = span_of(node, file)
          dispatch(node, file, span)
        rescue ex : Unsupported
          unsupported_node(ex, span_of(node, file))
        end

        private def dispatch(node : ::Crystal::ASTNode, file : String, span : IR::SourceSpan?) : Node
          handled = convert_outside(node, file, span)
          return handled if handled
          case node
          when ::Crystal::Expressions
            convert_sequence(node, file, span)
          when ::Crystal::ModuleDef, ::Crystal::ClassDef
            convert_scope(node, file, span)
          when ::Crystal::Def
            convert_def(node, file, span)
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

        # Nodes that leave the case dispatch: modifiers, control flow, state,
        # literals and declarations.  Nil means "not one of those", so dispatch
        # keeps looking.
        private def convert_outside(node : ::Crystal::ASTNode, file : String, span : IR::SourceSpan?) : Node?
          mechanical(node, file, span) ||
            convert_control(node, file, span) ||
            convert_state(node, file, span) ||
            convert_literal(node, file, span) ||
            convert_declaration(node, file, span)
        end

        # Declarations that only describe types.  A type alias names a nominal
        # type, which type syntax already reads by name, so the declaration
        # itself says nothing the IR records.  An enum names members the
        # compiler turns into types, which the IR does not model.
        private def convert_declaration(node : ::Crystal::ASTNode, file : String, span : IR::SourceSpan?) : Node?
          case node
          when ::Crystal::Alias
            NopNode.new(span)
          when ::Crystal::EnumDef
            raise Unsupported.new(
              IR::CutoffReason::Metaprogramming,
              "enums are not modelled: #{node.name.names.last} (#{enum_members(node)})",
              span,
            )
          when ::Crystal::TypeDeclaration
            convert_type_decl(node, file, span)
          end
        end

        private def enum_members(node : ::Crystal::EnumDef) : String
          names = node.members.compact_map { |member| member.as?(::Crystal::Arg).try(&.name) }
          names.join(", ")
        end

        # A local declaration keeps the declared type even when the value is
        # narrower, so a later read is typed by the declaration.  A field or a
        # class variable is a different construct: the IR has no per-class
        # table for declared slots, so it stays a cutoff.
        private def convert_type_decl(
          node : ::Crystal::TypeDeclaration,
          file : String,
          span : IR::SourceSpan?,
        ) : Node
          target = node.var
          unless target.is_a?(::Crystal::Var)
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "only a local type declaration is modelled: #{declaration_target(target)}",
              span,
            )
          end
          declared = type_of(node.declared_type, span)
          value = node.value.try { |child| convert(child, file) }
          TypeDeclNode.new(target.name, declared, value, span)
        end

        private def declaration_target(node : ::Crystal::ASTNode) : String
          case node
          when ::Crystal::Var         then node.name
          when ::Crystal::InstanceVar then node.name
          when ::Crystal::ClassVar    then node.name
          when ::Crystal::Path        then node.names.join("::")
          else                             node.class.to_s
          end
        end

        # Control flow that lowers onto the neutral tree's branch, loop and rescue
        # nodes.  Nil means "not control flow", so dispatch keeps looking.
        private def convert_control(node : ::Crystal::ASTNode, file : String, span : IR::SourceSpan?) : Node?
          case node
          when ::Crystal::If
            convert_if(node, file, span)
          when ::Crystal::Unless
            convert_unless(node, file, span)
          when ::Crystal::And, ::Crystal::Or
            convert_boolean(node, file, span)
          when ::Crystal::Not
            convert_not(node, file, span)
          when ::Crystal::Cast, ::Crystal::NilableCast
            convert_cast(node, file, span)
          when ::Crystal::Case
            convert_case(node, file, span)
          when ::Crystal::While, ::Crystal::Until
            convert_loop(node, file, span)
          when ::Crystal::ExceptionHandler
            convert_exception_handler(node, file, span)
          end
        end

        private def convert_if(node : ::Crystal::If, file : String, span : IR::SourceSpan?) : Node
          IfNode.new(convert(node.cond, file), convert(node.then, file), optional(node.else, file), span)
        end

        # `unless c then a else b end` runs `a` when `c` is false, so the two
        # branches trade places and the condition stays the same.
        private def convert_unless(node : ::Crystal::Unless, file : String, span : IR::SourceSpan?) : Node
          IfNode.new(convert(node.cond, file), convert(node.else, file), convert(node.then, file), span)
        end

        # `!x` is the same negation the Ruby frontend sees: a call named `!`
        # with the operand as its receiver.  The shared truthy narrowing then
        # flips the branch for `if !x`, so both frontends narrow alike.
        private def convert_not(node : ::Crystal::Not, file : String, span : IR::SourceSpan?) : Node
          CallNode.new(convert(node.exp, file), "!", [] of Node, nil, span)
        end

        # `x.as(T)` checks `x` at run time and yields `x` at `T`; `x.as?(T)`
        # yields `nil` when the check fails.  Both are the `is_a?` branch the
        # translator already narrows, and the passing side reads `x` back as the
        # narrowed local, so `y = x.as(T)` gets `y`'s type from the passing arm.
        # `as` raises on the failing side, so that arm is unreachable and reads
        # the operand back at its non-passing type; `as?` yields `nil` there.
        private def convert_cast(node : ::Crystal::Cast | ::Crystal::NilableCast, file : String, span : IR::SourceSpan?) : Node
          subject = convert(node.obj, file)
          type = type_of(node.to, span)
          test = IsANode.new(subject, type, false, span)
          passed = VarNode.new(cast_subject_name(subject), span)
          failing = node.is_a?(::Crystal::NilableCast) ? LitNode.new(nil, nil) : passed
          IfNode.new(test, passed, failing, span)
        end

        private def cast_subject_name(subject : Node) : String
          subject.is_a?(VarNode) ? subject.name : "__tartan_cast"
        end

        # `a && b` and `a || b` yield one side or the other, so the value is a
        # branch whose sides are the two operands.  Nothing is narrowed: neither
        # operand is a test the IR can model.
        private def convert_boolean(node : ::Crystal::And | ::Crystal::Or, file : String, span : IR::SourceSpan?) : Node
          left = convert(node.left, file)
          right = convert(node.right, file)
          return IfNode.new(left, right, left, span) if node.is_a?(::Crystal::And)
          IfNode.new(left, left, right, span)
        end

        # `case x when ... else ... end`.  `when` compares with `===`, which the
        # IR does not model, so the adapter keeps the subject as the test and the
        # arms as branches, exactly as the Ruby frontend does.
        private def convert_case(node : ::Crystal::Case, file : String, span : IR::SourceSpan?) : Node
          subject = node.cond.try { |child| convert(child, file) }
          arms = node.whens.map { |arm| convert_when(arm, file) }
          CaseNode.new(subject, arms, optional(node.else, file), span)
        end

        private def convert_when(node : ::Crystal::When, file : String) : WhenNode
          conditions = node.conds.map { |condition| convert(condition, file) }
          WhenNode.new(conditions, convert(node.body, file), span_of(node, file))
        end

        # `while c ... end` runs its body while `c` holds and `until c ... end`
        # while it does not; both may run zero times, so the value is the body's
        # type or nil either way.  `next`/`break` stay unsupported.
        private def convert_loop(node : ::Crystal::While | ::Crystal::Until, file : String, span : IR::SourceSpan?) : Node
          condition = convert(node.cond, file)
          condition = negated(condition) if node.is_a?(::Crystal::Until)
          LoopNode.new(condition, convert(node.body, file), span)
        end

        # A `while`-style loop takes a condition, so `until` is expressed by
        # negating one: the branch yields `false` when the test holds.
        private def negated(condition : Node) : Node
          IfNode.new(condition, LitNode.new(false, nil), LitNode.new(true, nil), nil)
        end

        # `begin`/`rescue`/`else`/`ensure`.  `else` and `ensure` do not change
        # the value, so they are translated for their own cutoffs and the result
        # is the union of the body and every rescue arm.  The arms are nested so
        # each contributes its type; only the first arm's exception variable is
        # typed, because the IR binds one name per rescue.
        private def convert_exception_handler(
          node : ::Crystal::ExceptionHandler,
          file : String,
          span : IR::SourceSpan?,
        ) : Node
          body = convert(node.body, file)
          optional(node.else, file)
          optional(node.ensure, file)
          rescues = node.rescues
          return body if rescues.nil? || rescues.empty?

          convert_rescue_clause(body, rescues, 0, file, span, false)
        end

        private def convert_rescue_clause(
          body : Node,
          rescues : Array(::Crystal::Rescue),
          index : Int32,
          file : String,
          span : IR::SourceSpan?,
          chained : Bool,
        ) : Node
          arm = rescues[index]
          handler = convert(arm.body, file)
          if index + 1 < rescues.size
            handler = convert_rescue_clause(handler, rescues, index + 1, file, span, true)
          end
          variable = index == 0 ? arm.name : nil
          RescueNode.new(body, handler, variable, span, caught_types(arm), chained)
        end

        private def caught_types(arm : ::Crystal::Rescue) : Array(String)
          types = arm.types
          return [] of String unless types
          types.compact_map do |type|
            type.names.join("::") if type.is_a?(::Crystal::Path)
          end
        end

        # Nodes with no runtime value of their own: visibility wraps the
        # expression it modifies, requires and annotations yield nothing, and
        # C bindings describe foreign functions rather than Crystal methods.
        private def mechanical(node : ::Crystal::ASTNode, file : String, span : IR::SourceSpan?) : Node?
          case node
          when ::Crystal::VisibilityModifier
            convert(node.exp, file)
          when ::Crystal::Include, ::Crystal::Extend
            # Method lookup is not modelled, so including or extending a module
            # adds no type the IR records: the methods of this file keep the
            # types their own bodies give them, as the Ruby frontend assumes.
            NopNode.new(span)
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
          saved = @@namespace.dup
          @@namespace.clear if node.name.global?
          @@namespace.concat(node.name.names)
          begin
            body = optional(node.body, file)
            return ModuleNode.new(node.name.to_s, body, span) if node.is_a?(::Crystal::ModuleDef)
            parent = node.superclass
            superclass = parent.is_a?(::Crystal::Path) ? parent.names.join("::") : nil
            ClassNode.new(node.name.to_s, body, span, superclass)
          ensure
            @@namespace = saved
          end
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
          return SelfNode.new(span) if node.name == "self"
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
          when ::Crystal::TypeDef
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

        # A default value is never evaluated: it runs in the caller's scope and
        # only says the argument is optional.  Its type comes from the
        # restriction, and a default with no restriction is `Top` because the
        # compiler infers one and the IR does not.
        private def convert_arg(arg : ::Crystal::Arg, file : String) : ParamNode
          type = arg.restriction.try { |restriction| type_of(restriction, span_of(arg, file)) }
          defaulted = !arg.default_value.nil?
          type ||= IR::Type::Top.new if defaulted
          kind = defaulted ? :optional : :required
          ParamNode.new(arg.name, type, span_of(arg, file), nil, kind)
        end

        private def convert_assign(node : ::Crystal::Assign, file : String, span : IR::SourceSpan?) : Node
          target = node.target
          value = convert(node.value, file)
          case target
          when ::Crystal::Var
            AssignNode.new(target.name, value, span)
          when ::Crystal::InstanceVar
            IvarWriteNode.new(target.name, value, span)
          when ::Crystal::Path
            ConstantWriteNode.new(target.names.join("::"), value, span)
          when ::Crystal::ClassVar
            raise class_var_unsupported(target.name, span)
          else
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "unsupported assignment target: #{target.class}",
              span,
            )
          end
        end

        # State a method reads or writes without declaring it: instance
        # variables, constants and the compound assignments.  Nil means "not
        # state", so dispatch keeps looking.
        private def convert_state(node : ::Crystal::ASTNode, file : String, span : IR::SourceSpan?) : Node?
          case node
          when ::Crystal::InstanceVar
            IvarReadNode.new(node.name, span)
          when ::Crystal::ClassVar
            raise class_var_unsupported(node.name, span)
          when ::Crystal::Path
            convert_path(node, span)
          when ::Crystal::OpAssign
            convert_op_assign(node, file, span)
          when ::Crystal::MultiAssign
            convert_multi_assign(node, file, span)
          end
        end

        # Class variables are class-level mutable state, which the IR does not
        # model in either frontend.
        private def class_var_unsupported(name : String, span : IR::SourceSpan?) : Unsupported
          Unsupported.new(IR::CutoffReason::UnsupportedSyntax, "class variables are not modelled: #{name}", span)
        end

        # `MAX` names one constant and `Config::MAX` names one by path; the
        # translator decides what the file knows about either name.
        private def convert_path(node : ::Crystal::Path, span : IR::SourceSpan?) : Node
          names = node.names
          return ConstantReadNode.new(names.first, span) if names.size == 1
          ConstantPathNode.new(names.join("::"), span)
        end

        # `x += v`, `@x += v`, `x ||= v` and `x &&= v`.  `||=` and `&&=` carry no
        # operator of their own; every other form names the binary operator it
        # applies to the value the slot held.
        private def convert_op_assign(node : ::Crystal::OpAssign, file : String, span : IR::SourceSpan?) : Node
          name, target = op_assign_slot(node.target, span)
          OpAssignNode.new(
            name,
            target,
            convert(node.value, file),
            op_assign_operator(node.op),
            op_assign_kind(node.op),
            span,
          )
        end

        private def op_assign_slot(
          target : ::Crystal::ASTNode,
          span : IR::SourceSpan?,
        ) : Tuple(String, OpAssignNode::Target)
          case target
          when ::Crystal::Var
            {target.name, OpAssignNode::Target::Local}
          when ::Crystal::InstanceVar
            {target.name, OpAssignNode::Target::Ivar}
          when ::Crystal::ClassVar
            raise class_var_unsupported(target.name, span)
          else
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "unsupported assignment target: #{target.class}",
              span,
            )
          end
        end

        private def op_assign_operator(op : String) : String?
          return if op == "||" || op == "&&"
          op
        end

        private def op_assign_kind(op : String) : OpAssignNode::Kind
          return OpAssignNode::Kind::Or if op == "||"
          return OpAssignNode::Kind::And if op == "&&"
          OpAssignNode::Kind::Operator
        end

        # `a, b = 1, 2`.  Only plain names are targets: a splat or an attribute
        # write on the left is a different construct, not another name for the
        # same value.
        private def convert_multi_assign(node : ::Crystal::MultiAssign, file : String, span : IR::SourceSpan?) : Node
          names = node.targets.map { |target| target.is_a?(::Crystal::Var) ? target.name : nil }
          if names.empty? || names.any?(Nil)
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "a multiple assignment with more than plain names",
              span,
            )
          end
          MultiAssignNode.new(names.compact, multi_value(node, file), span)
        end

        # One right-hand side feeds every name.  Several values are a list
        # literal, which the translator splits positionally.
        private def multi_value(node : ::Crystal::MultiAssign, file : String) : Node
          return convert(node.values.first, file) if node.values.size == 1
          parts = node.values.map { |child| convert(child, file) }
          ConstructNode.new("Array", parts, IR::Type::Nominal.new("Array"), nil, (0...parts.size).to_a)
        end

        # A literal list, tuple, range, regex, char or interpolated string.  The
        # IR has no constructor node, so the value becomes a call whose callee
        # names the constructor and whose return type is the type it builds; the
        # parts are still walked, so a call or an unsupported node inside one
        # still shows up.
        private def convert_literal(node : ::Crystal::ASTNode, file : String, span : IR::SourceSpan?) : Node?
          case node
          when ::Crystal::StringInterpolation
            construct("String", IR::Type::StringTy.new, span, node.expressions, file)
          when ::Crystal::CharLiteral
            construct("Char", IR::Type::Nominal.new("Char"), span, [] of ::Crystal::ASTNode, file)
          when ::Crystal::ArrayLiteral
            convert_list(node.elements, "Array", file, span)
          when ::Crystal::TupleLiteral
            convert_list(node.elements, "Tuple", file, span)
          when ::Crystal::RangeLiteral
            convert_list([node.from, node.to] of ::Crystal::ASTNode, "Range", file, span)
          when ::Crystal::RegexLiteral
            construct("Regex", IR::Type::Nominal.new("Regex"), span, [node.value] of ::Crystal::ASTNode, file)
          when ::Crystal::HashLiteral
            convert_hash(node, file, span)
          end
        end

        # Every part of a list describes its element type.
        private def convert_list(
          parts : Array(::Crystal::ASTNode),
          name : String,
          file : String,
          span : IR::SourceSpan?,
        ) : Node
          construct(name, IR::Type::Nominal.new(name), span, parts, file, (0...parts.size).to_a)
        end

        # A hash is a flat list of keys and values, so only the values describe
        # the element type and only the keys describe the key type.
        private def convert_hash(node : ::Crystal::HashLiteral, file : String, span : IR::SourceSpan?) : Node
          pairs = node.entries.flat_map { |entry| [entry.key, entry.value] of ::Crystal::ASTNode }
          keys = (0...pairs.size).select(&.even?)
          values = (0...pairs.size).select(&.odd?)
          construct("Hash", IR::Type::Nominal.new("Hash"), span, pairs, file, values, keys)
        end

        private def construct(
          name : String,
          type : IR::Type,
          span : IR::SourceSpan?,
          parts : Array(::Crystal::ASTNode),
          file : String,
          indexes : Array(Int32) = [] of Int32,
          keys : Array(Int32) = [] of Int32,
        ) : Node
          args = parts.map { |part| convert(part, file) }
          ConstructNode.new(name, args, type, span, indexes, keys)
        end

        private def convert_call(node : ::Crystal::Call, file : String, span : IR::SourceSpan?) : Node
          if node.name == "new" && (generic = node.obj).is_a?(::Crystal::Generic)
            return construct_generic(generic, node, file, span)
          end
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

        # `Array(Int32).new`: the constructor call names the generic type, so
        # the value carries the type arguments the expression spelled out.
        private def construct_generic(
          generic : ::Crystal::Generic,
          node : ::Crystal::Call,
          file : String,
          span : IR::SourceSpan?,
        ) : Node
          args = node.args.map { |arg| convert(arg, file) }
          type = type_of(generic, span)
          name = type.is_a?(IR::Type::Nominal) ? type.name : generic.name.to_s
          ConstructNode.new(name, args, type, span)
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
        private def type_of(
          node : ::Crystal::ASTNode,
          span : IR::SourceSpan?,
          seen : Set(String) = Set(String).new,
          namespace : Array(String) = @@namespace,
        ) : IR::Type
          case node
          when ::Crystal::Path
            path_type(node, span, seen, namespace)
          when ::Crystal::Union
            IR::Type::Union.new(node.types.map { |member| type_of(member, span, seen, namespace) })
          when ::Crystal::Generic
            generic_type(node, span, seen, namespace)
          else
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "unsupported type syntax: #{node.class}",
              span,
            )
          end
        end

        private def generic_type(
          node : ::Crystal::Generic,
          span : IR::SourceSpan?,
          seen : Set(String),
          namespace : Array(String),
        ) : IR::Type
          if (path = node.name).is_a?(::Crystal::Path) && (resolved = resolve_alias(path, namespace))
            name, entry = resolved
            return expand_alias(name, entry, span, seen)
          end
          name = node.name.to_s
          args = node.type_vars.map { |arg| type_of(arg, span, seen, namespace) }
          return IR::Type::Tuple.new(args) if name == "Tuple"
          IR::Type::Nominal.new(name, args)
        end

        # Expands an alias to the type it names.  A cycle is a cutoff rather
        # than a stack overflow.
        private def expand_alias(
          name : String,
          entry : AliasDefinition,
          span : IR::SourceSpan?,
          seen : Set(String),
        ) : IR::Type
          if seen.includes?(name)
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "recursive type alias: #{name}",
              span,
            )
          end
          nested = seen.dup
          nested.add(name)
          type_of(entry.value, span, nested, entry.namespace)
        end

        private def resolve_alias(
          path : ::Crystal::Path,
          namespace : Array(String),
        ) : {String, AliasDefinition}?
          alias_candidates(path, namespace).each do |candidate|
            return if @@ambiguous_aliases.includes?(candidate)
            if entry = @@aliases[candidate]?
              return {candidate, entry}
            end
            return if @@declared_types.includes?(candidate)
          end
          nil
        end

        # A path resolves from the innermost namespace outward; `::` pins it to
        # the top level.
        private def alias_candidates(path : ::Crystal::Path, namespace : Array(String)) : Array(String)
          return [path.names.join("::")] if path.global?
          candidates = [] of String
          depth = namespace.size
          while depth >= 0
            candidates << (namespace[0, depth] + path.names).join("::")
            depth -= 1
          end
          candidates
        end

        private def unsupported_node(ex : Unsupported, span : IR::SourceSpan?) : UnsupportedNode
          UnsupportedNode.new(ex.reason, ex.detail, ex.span || span)
        end

        private def path_type(
          node : ::Crystal::Path,
          span : IR::SourceSpan?,
          seen : Set(String),
          namespace : Array(String),
        ) : IR::Type
          if resolved = resolve_alias(node, namespace)
            full_name, entry = resolved
            return expand_alias(full_name, entry, span, seen)
          end
          name = node.names.last
          return IR::Type::IntTy.new if INTEGER_TYPES.includes?(name)
          return IR::Type::FloatTy.new if FLOAT_TYPES.includes?(name)
          if primitive = PRIMITIVES[name]?
            return primitive
          end
          IR::Type::Nominal.new(name)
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
