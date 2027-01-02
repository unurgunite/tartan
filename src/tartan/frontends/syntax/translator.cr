require "../../ir"
require "../../contracts"

require "./nodes"
require "./call_site"
require "./symbol_table"
require "./unsupported"

module Tartan
  module Frontends
    module Syntax
      # Turns a neutral method node into IR.
      #
      # The translator tracks the type of every local, because the IR has no
      # inference of its own.  A local without a known type is a frontend bug.
      class Translator
        # Types whose `<<` returns the receiver instead of the appended value.
        COLLECTIONS = %w[Array Hash String]

        # Calls that put a value into a collection the receiver names.
        # Calls that end a path instead of returning a value.
        RAISES = %w[raise fail]

        # Built-in Ruby exception inheritance.  A rescue catches a raise when
        # the raised class is the rescued class or one of its descendants.
        EXCEPTION_PARENTS = {
          "NoMemoryError"       => "Exception",
          "ScriptError"         => "Exception",
          "LoadError"           => "ScriptError",
          "NotImplementedError" => "ScriptError",
          "SyntaxError"         => "ScriptError",
          "SecurityError"       => "Exception",
          "SignalException"     => "Exception",
          "Interrupt"           => "SignalException",
          "SystemExit"          => "Exception",
          "SystemStackError"    => "Exception",
          "StandardError"       => "Exception",
          "ArgumentError"       => "StandardError",
          "EncodingError"       => "StandardError",
          "FiberError"          => "StandardError",
          "IOError"             => "StandardError",
          "EOFError"            => "IOError",
          "IndexError"          => "StandardError",
          "KeyError"            => "IndexError",
          "StopIteration"       => "IndexError",
          "LocalJumpError"      => "StandardError",
          "NameError"           => "StandardError",
          "NoMethodError"       => "NameError",
          "RangeError"          => "StandardError",
          "FloatDomainError"    => "RangeError",
          "RegexpError"         => "StandardError",
          "RuntimeError"        => "StandardError",
          "FrozenError"         => "RuntimeError",
          "SystemCallError"     => "StandardError",
          "ThreadError"         => "StandardError",
          "TypeError"           => "StandardError",
          "ZeroDivisionError"   => "StandardError",
        }

        WRITES = %w[[]= store << push unshift append prepend concat]

        # Calls a hash answers by yielding each entry's key and value.
        PAIRS = %w[
          each each_pair map collect flat_map select filter select! reject filter! reject!
          filter_map find detect find_all any? all? none? count delete_if keep_if
          sort_by min_by max_by group_by partition sum
        ]

        # Calls a hash answers by yielding only the key or only the value.
        KEY_ONLY   = %w[each_key transform_keys]
        VALUE_ONLY = %w[each_value transform_values]

        # `X.new` on one of these builds a class instead of an instance of `X`.
        CLASS_FACTORIES = %w[Struct Class Module]

        # Constants this file assigns a value built by one of CLASS_FACTORIES.
        # The constant holds the class itself, not an instance of it.
        property class_constants : Set(String) = Set(String).new
        # Classes and modules the file defines: a bare name for one is a class object.
        property class_names : Set(String) = Set(String).new

        property assumptions : Array(IR::Assumption) = [] of IR::Assumption
        # Exception superclasses declared in the source file, by name.
        property exception_parents : Hash(String, String) = {} of String => String

        # Instance variables written by this method, by the write itself or by a
        # `self.x = v` setter.  A read this method makes after the write sees it;
        # a read from another method sees the class-wide table, which this one
        # feeds.
        getter ivars = Hash(String, IR::Type).new

        def initialize(
          @table : SymbolTable,
          @file : String,
          @contracts : Contracts::Registry = Contracts.default,
          @provider : String = "crystal",
          @untyped_params : Bool = false,
          @declarations : Contracts::Declarations::Set? = nil,
          @constants : Hash(String, IR::Type) = {} of String => IR::Type,
        )
          @locals = Hash(String, IR::Type).new
          @declared_locals = Set(String).new # typed by annotation or declaration
          # What a guard branch proved about an instance variable, which holds
          # only until a write or a call that may run other code reaches it.
          @ivar_narrowing = Hash(String, IR::Type).new
          # Globals written by this method; a call that may mutate the receiver
          # clears them, and another file may hold a global.
          @globals = Hash(String, IR::Type).new
          @returns = [] of IR::Type # value types of explicit `return`s
          @parameters = [] of IR::Parameter
          @symbol = ""; @declared = nil.as(IR::Type?)
          @cutoffs = [] of IR::CutoffEvent; @hypotheses = [] of IR::Hypothesis
          # Whether the expression being translated is the body itself, where a
          # promise from the signature answers for an unresolved call.
          @tail_call = false
          # Whether the method being translated is a class method, which decides
          # which kind of sibling a call without a receiver reaches.
          @class_method = false
          @declaration = nil.as(Contracts::Declarations::Signature?)
          @used_declaration = nil.as(Contracts::Declarations::Signature?)
        end

        # Types of same-file methods, from a pass that ran before this one.
        property callee_types : CalleeTypes?
        # The local a `case` tests, if this case has a plain local subject.
        property current_case_subject : String? = nil
        # Globals written by files translated earlier in the same run.
        property shared_globals : Hash(String, IR::Type)? = nil
        # Fields whose type the class's `initialize` establishes.
        property class_ivars : Hash(String, IR::Type) = {} of String => IR::Type
        # Fields the class writes with a value nobody typed.  A read that has to
        # fall back to the class-wide table sees `Top` for them: the field is
        # unknown, not `nil`, and an unknown type can cut a goal off but cannot
        # refute it.
        property untyped_ivars : Set(String)? = nil
        # `alias $new $old`: a second name for the same global slot.
        property global_aliases : Hash(String, String) = {} of String => String
        # The type of the method being translated, once it is known.
        property owner : String?

        # The symbol, owner and kind of the method being translated, which later
        # steps read (a call without a receiver looks the callee up by them).
        private def start(node : DefNode, owner : String?) : Nil
          @returns.clear
          @symbol = IR::Method.symbol_for(owner, node.name, node.class_method?)
          @owner = owner
          @class_method = node.class_method?
          @declaration = bindable_declaration(owner, node)
          @used_declaration = @declaration
          record_external_declaration(@declaration) if @declaration
        end

        # An external gem signature is a premise, never a silent axiom.  The
        # report carries the gem, version, source file, digest and trust status.
        private def record_external_declaration(signature : Contracts::Declarations::Signature?) : Nil
          external = @declarations.try(&.external)
          return unless external && signature
          file = external.files.first?
          assumption = IR::Assumption.new(
            "external_signature", signature.symbol,
            external.gem, external.version, file.try(&.path), external.digest,
            @declarations.try(&.trust_status),
          )
          @assumptions << assumption unless @assumptions.includes?(assumption)
        end

        private def external_declarations? : Bool
          @declarations.try(&.external?) == true
        end

        getter cutoffs : Array(IR::CutoffEvent)
        getter hypotheses : Array(IR::Hypothesis)
        # Every call expression this translator saw, with the types inferred at
        # the site, for the interfile call-site pass.
        getter call_sites = [] of CallSite
        # The imported signature this method was proved against, if any.
        getter used_declaration : Contracts::Declarations::Signature?

        def translate(node : DefNode, owner : String? = nil) : IR::Method
          start(node, owner)
          problem = node.problem
          raise_problem(problem) if problem
          body = node.body
          raise abstract_method(node) unless body
          @declared = node.return_type || declared_return(node)
          bind_params(node)
          @tail_call = body.is_a?(CallNode)
          expr = translate_expr(body)
          @tail_call = false
          record_raise_path(expr)
          declared = @declared || inferred_return(expr)
          export_globals
          IR::Method.new(
            node.name, @parameters, declared, expr, nil, node.span, @hypotheses,
            owner, node.class_method?, method_assumptions,
          )
        end

        private def method_assumptions : Array(IR::Assumption)
          from_hypotheses = @hypotheses.map do |hypothesis|
            IR::Assumption.new("hypothesis", "#{hypothesis.symbol} #{hypothesis.contract} (#{hypothesis.id})")
          end
          (@assumptions + from_hypotheses).uniq
        end

        # A path that raises ends in `Bot`, so the declared return type says
        # nothing about it.  The report names that path instead of letting
        # bottom pass silently.
        private def record_raise_path(expr : IR::Expr) : Nil
          return unless uncaught_raise?(expr)
          record_assumption("raise_path", "#{@symbol} raises on some path instead of returning")
        end

        # A raise in the protected body of a rescue is caught when the handler
        # has no class filter or names the raised class; a known mismatched
        # class or a raise in a handler still leaves the method.
        private def uncaught_raise?(node : IR::Expr) : Bool
          case node
          when IR::Rescue
            rescue_raise?(node)
          else
            return true if raise_node?(node)
            IR::Size.children(node).any? { |child| uncaught_raise?(child) }
          end
        end

        # Raises in a chained rescue wrapper's body are handler raises, not a
        # protected body, so later clauses of the same rescue do not catch them.
        private def rescue_raise?(node : IR::Rescue) : Bool
          return uncaught_raise?(node.body) || uncaught_raise?(node.rescue_body) if node.chained?
          protected_raise = uncaught_raise_under?(node.body, node.caught)
          protected_raise || uncaught_raise?(node.rescue_body)
        end

        private def uncaught_raise_under?(node : IR::Expr, caught : Array(String)) : Bool
          return !caught_by?(node, caught) if raise_node?(node)
          return uncaught_raise?(node) if node.is_a?(IR::Rescue)
          IR::Size.children(node).any? { |child| uncaught_raise_under?(child, caught) }
        end

        private def caught_by?(node : IR::Expr, caught : Array(String)) : Bool
          name = raise_class(node)
          filters = caught.empty? ? [default_rescue_class] : caught
          return filters.includes?("Exception") if name.nil?

          filters.any? { |filter| exception_descendant?(name, filter) }
        end

        # `rescue` without a class catches StandardError in Ruby and Exception
        # in Crystal; an explicit `rescue Exception` catches everything.
        private def default_rescue_class : String
          @provider == "ruby" ? "StandardError" : "Exception"
        end

        private def parent_of(name : String) : String?
          @exception_parents[name]? || EXCEPTION_PARENTS[name]?
        end

        private def exception_descendant?(name : String, parent : String) : Bool
          return true if name == parent
          return true if parent == "Exception"

          current = parent_of(name)
          while current
            return true if current == parent
            current = parent_of(current)
          end
          false
        end

        private def raise_class(node : IR::Expr) : String?
          case node
          when IR::Raise
            exception_class(node.value)
          when IR::Call
            return unless RAISES.includes?(node.callee)
            arg = node.args.first?
            return "RuntimeError" unless arg
            exception_class(arg)
          end
        end

        private def exception_class(node : IR::Expr) : String?
          case node
          when IR::ConstantRead
            node.name
          when IR::Var
            type = node.static_type.normalize
            type.name if type.is_a?(IR::Type::Nominal)
          when IR::Call
            type = node.return_type.normalize
            type.name if type.is_a?(IR::Type::Nominal)
          when IR::Literal
            value = node.value
            "RuntimeError" if value.is_a?(String)
          end
        end

        private def raise_node?(node : IR::Expr) : Bool
          case node
          when IR::Raise
            true
          when IR::Call
            RAISES.includes?(node.callee) || node.return_type.normalize.is_a?(IR::Type::Bot)
          else
            false
          end
        end

        private def class_ivar(name : String) : IR::Type?
          owner = @owner
          return unless owner
          key = "#{owner}/@#{name.lchop('@')}"
          return IR::Type::Top.new if @untyped_ivars.try(&.includes?(key))
          @class_ivars[key]?
        end

        # A global written here is visible to files translated later.  A union
        # keeps two methods that write one name from narrowing each other.
        private def export_globals : Nil
          shared = @shared_globals
          return unless shared
          @globals.each do |name, type|
            old = shared[name]?
            shared[name] = old.nil? ? type : IR::Type::Union.new([old, type]).normalize
          end
        end

        # Types a file-level constant initializer.  A value the translator
        # cannot type leaves the constant unknown instead of failing the file.
        def type_of(node : Node, symbol : String) : IR::Type
          @symbol = symbol
          @unresolved_constants = [] of String
          if class_factory(node)
            # `X = Struct.new(...)` builds a class and Ruby names it after the
            # constant, so the constant holds that class. Its instances are of
            # `X`, which is what a later `X.new` builds.
            @class_constants << symbol
            return IR::Type::Nominal.new(symbol.split("::").last)
          end
          translate_expr(node).static_type.normalize
        rescue Unsupported | InternalError
          IR::Type::Top.new
        end

        # The receiver of a call that builds a class rather than an instance of
        # one: `Struct.new`, `Class.new`, `Module.new`.
        private def class_factory(node : Node) : String?
          return unless node.is_a?(CallNode)
          return unless node.name == "new"
          reference = case receiver = node.receiver
                      when ConstantReadNode then receiver.name
                      when ConstantPathNode then receiver.path
                      end
          return unless reference
          last = reference.split("::").last
          last if CLASS_FACTORIES.includes?(last)
        end

        # Constants this file assigns but whose value was not known yet when the
        # initializer was typed.  The frontend retries them in dependency order.
        getter unresolved_constants = [] of String

        # An annotation wins over an imported signature, because the source is
        # closer to the code than the file that described it.
        private def declared_return(node : DefNode) : IR::Type?
          return unless @declaration
          return unless @declaration.try(&.bindable?)
          @declaration.try { |signature| resolve_self(signature.return_type) }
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
          reject_stale_arity(node)
          reject_stale_kinds(node)
          positional = 0
          node.params.each do |param|
            restricted = param.type
            declared = restricted || declared_param(param, positional)
            record_param_assumption(param, restricted) if declared
            type = declared || untyped_param(param)
            @declared_locals << param.name if declared
            positional += 1 unless param.keyword?
            @locals[param.name] = type
            @parameters << IR::Parameter.new(param.name, type)
            # A default value runs before the body and may bind its own locals,
            # as in `def f(x = (seen = true; nil))`.
            record_defaults(param.default)
          end
        end

        private def record_param_assumption(param : ParamNode, restricted : IR::Type?) : Nil
          if restricted
            @assumptions << IR::Assumption.new("annotation", "#{@symbol} param #{param.name}")
          elsif declaration = @declaration
            unless external_declarations?
              @assumptions << IR::Assumption.new("declaration", "#{declaration.symbol} param #{param.name}")
            end
          end
        end

        private def record_assumption(source : String, reference : String) : Nil
          @assumptions << IR::Assumption.new(source, reference)
        end

        # Binds the locals a default value assigns, without translating it: the
        # value itself does not reach the body, but the names it binds do.
        private def record_defaults(node : Node?) : Nil
          case node
          when AssignNode
            @locals[node.name] = literal_type(node.value)
            record_defaults(node.value)
          when SeqNode
            node.nodes.each { |child| record_defaults(child) }
          end
        end

        private def literal_type(node : Node) : IR::Type
          case node
          when LitNode then IR::Literal.new(node.value).static_type.normalize
          else              IR::Type::Top.new
          end
        end

        # A declaration that names parameter kinds the binder cannot map is
        # declined rather than fatal: the method translated before the document
        # arrived, and a document may only add information, never take it away.
        # Declining leaves the signature unused, so it is reported as such.
        private def bindable_declaration(owner : String?, node : DefNode) : Contracts::Declarations::Signature?
          declaration = @declarations.try(&.lookup(owner, node.name, node.class_method?))
          return unless declaration
          declaration if declaration.bindable?
        end

        # A signature with a different number of parameters is stale, and binding
        # it positionally would line the declared list up against the wrong
        # locals, so the source and the document genuinely disagree here.
        private def reject_stale_arity(node : DefNode) : Nil
          declaration = @declaration
          return unless declaration
          return if declaration.params.size == node.params.size
          raise Unsupported.new(
            IR::CutoffReason::UnsupportedSyntax,
            "declared signature of #{declaration.symbol} has #{declaration.params.size} parameters, the source has #{node.params.size}",
            node.span,
          )
        end

        # A keyword parameter is passed by name, so the declaration has to call it
        # by the same name.  The position of a positional parameter is the only
        # thing that names it, so that is what is matched.
        private def declared_param(param : ParamNode, positional : Int32) : IR::Type?
          signature = @declaration
          return unless signature
          if param.keyword?
            signature.params.find { |entry| entry.kind.keyword? && entry.name == param.name }.try { |entry| resolve_self(entry.type) }
          else
            signature.params.select { |entry| !entry.kind.keyword? }[positional]?.try { |entry| resolve_self(entry.type) }
          end
        end

        # A declared keyword parameter and a positional one are passed
        # differently, so a signature whose keywords do not line up with the
        # source describes another method: binding it by position would give a
        # parameter a type the caller never passes.
        private def reject_stale_kinds(node : DefNode) : Nil
          signature = @declaration
          return unless signature
          declared = signature.params.map(&.kind.keyword?)
          source = node.params.map(&.keyword?)
          return if declared == source
          raise Unsupported.new(
            IR::CutoffReason::UnsupportedSyntax,
            "declared signature of #{signature.symbol} takes its parameters differently than the source",
            node.span,
          )
        end

        # A language without annotations (Ruby) cannot declare a parameter
        # type, so the parameter is `Top`: nothing is assumed about it and any
        # call on it stays a cutoff.
        private def untyped_param(param : ParamNode) : IR::Type
          return IR::Type::Top.new if @untyped_params
          raise missing_contract(param)
        end

        private def missing_contract(param : ParamNode) : Unsupported
          Unsupported.new(
            IR::CutoffReason::MissingContract,
            "parameter #{param.name} needs a declared type",
            param.span,
          )
        end

        private def translate_expr(node : Node) : IR::Expr
          clear_tail(node)
          case node
          when SeqNode          then translate_seq(node)
          when IvarReadNode     then translate_ivar_read(node)
          when GlobalReadNode   then translate_global_read(node)
          when IvarWriteNode    then translate_ivar_write(node)
          when GlobalWriteNode  then translate_global_write(node)
          when ConstantReadNode then translate_constant_read(node)
          when IfNode           then translate_if(node)
          when IsANode          then translate_test(node)
          when AssignNode       then translate_assign(node)
          when CallNode         then translate_call(node)
          when SelfNode         then self_value(node)
          else                       translate_structure(node)
          end
        end

        private def translate_structure(node : Node) : IR::Expr
          case node
          when ConstantWriteNode then raise constant_inside_method(node)
          when CaseNode          then translate_case(node)
          when RescueNode        then translate_rescue(node)
          when ConstructNode     then translate_construct(node)
          when OpAssignNode      then translate_op_assign(node)
          when MultiAssignNode   then translate_multi_assign(node)
          when LoopNode          then translate_loop(node)
          when TypeDeclNode      then translate_type_decl(node)
          else                        translate_leaf(node)
          end
        end

        private def translate_loop(node : LoopNode) : IR::Expr
          condition = translate_expr(node.condition)
          saved = @locals.dup
          body = translate_expr(node.body)
          @locals = merge_locals(saved, [@locals.dup, saved])
          IR::Loop.new(condition, body).with_span(node.span)
        end

        private def inferred_return(expr : IR::Expr) : IR::Type
          # An early return typed top would turn every such method into a cutoff,
          # so it is left out of the method type instead.
          known = @returns.reject { |type| type.normalize.is_a?(IR::Type::Top) }
          inferred = known.empty? ? expr.static_type : union_types([expr.static_type] + known)
          inferred.normalize
        end

        private def translate_leaf(node : Node) : IR::Expr
          case node
          when VarNode then translate_var(node)
          when LitNode then IR::Literal.new(node.value).with_span(node.span)
          when ReturnNode
            value = translate_expr(node.value)
            @returns << value.static_type
            IR::Return.new(value).with_span(node.span)
          when NopNode          then IR::Literal.new(nil).with_span(node.span)
          when UnsupportedNode  then raise_problem(node)
          when ConstantPathNode then translate_constant_path(node)
          else                       raise unsupported_expression(node)
          end
        end

        # A constant named by its path is typed by its single assignment in the
        # file when there is one.  Otherwise it is an object of some class the
        # file does not describe, so its type is that class: nothing is claimed
        # about its value, only about what the name says.
        private def translate_constant_path(node : ConstantPathNode) : IR::Expr
          type = @constants[node.path]?
          # A path the file assigns to something it cannot type still names a
          # class: what is known is what the name says, not what it holds.
          if type.nil? || type.normalize.is_a?(IR::Type::Top)
            return IR::Var.new(node.path, IR::Type::Nominal.new(node.path)).with_span(node.span)
          end
          premise(type, node.path)
          IR::ConstantRead.new(node.path, type.normalize).with_span(node.span)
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

        # A value built from parts.  The IR has no constructor expression, and
        # the type is what a proof needs, so it appears as a call whose callee
        # names the constructor and whose return type is the type it builds.
        private def translate_construct(node : ConstructNode) : IR::Expr
          args = node.args.map { |arg| translate_expr(arg) }
          IR::Call.new(node.name, args, construct_type(node, args), IR::Purity::Pure).with_span(node.span)
        end

        # A list carries the union of its parts as its element type, and a hash
        # the union of its keys and of its values.  An empty list says nothing
        # about its future elements, so it stays unparameterised rather than
        # claiming `bot`.
        private def construct_type(node : ConstructNode, args : Array(IR::Expr)) : IR::Type
          # A tuple is positional: each element keeps its own type rather than
          # collapsing into one union.
          return IR::Type::Tuple.new(args.map(&.static_type)) if node.name == "Tuple"
          element = union_of(node.element_indexes, args)
          # `Top` says nothing about the elements, so it is not a parameter: an
          # `Array(Top)` and an `Array` would have to be checked the same way.
          return node.type if element.nil? || element.is_a?(IR::Type::Top)
          return IR::Type::Nominal.new(node.name, [element]) unless node.name == "Hash"
          # A hash with entries names both halves even when nothing is known
          # about the keys, which is the shape a write produces too.
          key = union_of(node.key_indexes, args) || IR::Type::Top.new
          IR::Type::Nominal.new(node.name, [key, element])
        end

        # The union of the arguments at the given positions, or nil when there
        # are none.
        private def union_of(indexes : Array(Int32), args : Array(IR::Expr)) : IR::Type?
          types = indexes.compact_map { |index| args[index]? }.map(&.static_type)
          return if types.empty?
          IR::Type::Union.new(types).normalize
        end

        # `case`/`when` selects a branch, so it is a branch per arm.  Nothing is
        # narrowed: `when` compares with `===`, which the IR does not model, so
        # the tested value keeps its type and the result is the union of every
        # arm.
        private def translate_case(node : CaseNode) : IR::Expr
          subject = node.subject.try { |child| translate_expr(child) }
          previous = @current_case_subject
          @current_case_subject = node.subject.is_a?(VarNode) ? node.subject.as(VarNode).name : nil
          saved = @locals.dup
          result = translate_else_of_case(node)
          arms = [@locals.dup]
          node.whens.reverse_each do |arm|
            @locals = saved.dup
            narrow_when(arm, saved)
            body = translate_expr(arm.body)
            arms << @locals.dup
            result = IR::Branch.new(IR::Predicate::Truthy, test_for(arm, subject), body, result).with_span(arm.span)
          end
          @locals = merge_locals(saved, arms)
          @current_case_subject = previous
          result
        end

        # `when nil` on a local subject narrows the arm to nil; any other arm
        # narrows the falsy members away, since it is reached only when the
        # subject is neither nil nor false.
        private def narrow_when(arm : WhenNode, saved : Hash(String, IR::Type)) : Nil
          subject = @current_case_subject
          return unless subject
          current = saved[subject]?
          return unless current
          condition = arm.conditions.first?
          return unless arm.conditions.size == 1 && condition
          if condition.is_a?(LitNode) && condition.value.nil?
            kept = members_of(current).select(IR::Type::NilTy)
            @locals[subject] = IR::Type::Union.new(kept).normalize unless kept.empty?
          else
            narrowed = truthy_type(current)
            @locals[subject] = narrowed if narrowed
          end
        end

        private def members_of(type : IR::Type) : Array(IR::Type)
          normalized = type.normalize
          normalized.is_a?(IR::Type::Union) ? normalized.members : [normalized]
        end

        # A `when` condition is a `===` call, which is not modelled.  The
        # subject is the value under test, so it stands in as the test; the
        # result type is the union of every arm either way.
        private def test_for(arm : WhenNode, subject : IR::Expr?) : IR::Expr
          return subject if subject
          first = arm.conditions.first?
          first ? translate_expr(first) : IR::Literal.new(nil)
        end

        private def translate_else_of_case(node : CaseNode) : IR::Expr
          else_node = node.else_node
          else_node ? translate_expr(else_node) : IR::Literal.new(nil)
        end

        # The body runs first and may raise, so the value is either the body's
        # type or the rescue's.
        private def translate_rescue(node : RescueNode) : IR::Expr
          body = translate_expr(node.body)
          # `rescue => e` binds the exception for the rescue body only.
          saved = @locals.dup
          if variable = node.variable
            @locals[variable] = IR::Type::Nominal.new("Exception")
          end
          rescue_body = translate_expr(node.rescue_body)
          @locals = saved
          # The bound name is part of the IR so a report can say which variable
          # carries the exception; its type is the one the body saw.
          exception_type = variable ? IR::Type::Nominal.new("Exception") : nil
          IR::Rescue.new(body, rescue_body, exception_type, variable, node.caught, node.chained?).with_span(node.span)
        end

        private def translate_if(node : IfNode) : IR::Expr
          condition = node.cond
          return translate_test_if(node, condition) if condition.is_a?(IsANode)
          translate_truthy_if(node, condition)
        end

        # `x.is_a?(C)` and `x.nil?` refine the tested local, so each branch
        # knows a narrower type than the local had before the test.
        private def translate_test_if(node : IfNode, condition : IsANode) : IR::Expr
          subject = translate_expr(condition.subject)
          saved = @locals.dup
          then_branch, else_branch, merged = translate_branches(
            node, saved, -> { narrow(condition, negated: false) }, -> { narrow(condition, negated: true) },
          )
          @locals = merged
          IR::Branch.new(
            predicate(condition),
            subject,
            then_branch,
            else_branch,
            condition.type,
          ).with_span(node.span)
        end

        # Any other condition selects a branch but refines nothing, so the
        # branch takes the union of both sides and assignments made inside a
        # branch are rolled back because it may not run.
        private def translate_truthy_if(node : IfNode, condition : Node) : IR::Expr
          subject = translate_expr(condition)
          saved = @locals.dup
          then_branch, else_branch, merged = translate_branches(
            node, saved, -> { narrow_truthy(condition, holds: true) }, -> { narrow_truthy(condition, holds: false) },
          )
          @locals = merged
          IR::Branch.new(
            IR::Predicate::Truthy,
            subject,
            then_branch,
            else_branch,
          ).with_span(node.span)
        end

        # Translates both arms of an `if` under their own narrowed state and
        # joins what continues after it.  An arm that raises or returns cannot
        # reach the code after the `if`, so its state is not merged back.
        private def translate_branches(
          node : IfNode,
          saved : Hash(String, IR::Type),
          then_narrow : Proc(Nil),
          else_narrow : Proc(Nil),
        ) : Tuple(IR::Expr, IR::Expr, Hash(String, IR::Type))
          saved_ivars = @ivar_narrowing.dup
          then_narrow.call
          then_branch = translate_expr(node.then_node)
          then_state = branch_state
          restore_state(saved, saved_ivars)
          else_narrow.call
          else_branch = translate_else(node)
          else_state = branch_state
          @locals = continuation_locals(saved, then_branch, else_branch, then_state[0], else_state[0])
          @ivar_narrowing = continuation_ivars(then_branch, else_branch, then_state[1], else_state[1])
          {then_branch, else_branch, @locals}
        end

        private def branch_state : Tuple(Hash(String, IR::Type), Hash(String, IR::Type))
          {@locals.dup, @ivar_narrowing.dup}
        end

        private def restore_state(saved : Hash(String, IR::Type), saved_ivars : Hash(String, IR::Type)? = nil) : Nil
          @locals = saved.dup
          @ivar_narrowing = saved_ivars.dup if saved_ivars
        end

        # The locals that hold after the branch.  When one arm terminates the
        # other arm is the only path that continues.
        private def continuation_locals(
          saved : Hash(String, IR::Type),
          then_branch : IR::Expr,
          else_branch : IR::Expr,
          then_locals : Hash(String, IR::Type),
          else_locals : Hash(String, IR::Type),
        ) : Hash(String, IR::Type)
          then_ends = terminates?(then_branch)
          else_ends = terminates?(else_branch)
          return else_locals if then_ends && !else_ends
          return then_locals if else_ends && !then_ends
          merge_locals(saved, [then_locals, else_locals])
        end

        # The instance-variable facts that hold after the branch.  A field the
        # two arms disagree on keeps the union; a field only one arm knows is
        # dropped, because the other arm may leave the class-wide type.
        private def continuation_ivars(
          then_branch : IR::Expr,
          else_branch : IR::Expr,
          then_ivars : Hash(String, IR::Type),
          else_ivars : Hash(String, IR::Type),
        ) : Hash(String, IR::Type)
          then_ends = terminates?(then_branch)
          else_ends = terminates?(else_branch)
          return else_ivars if then_ends && !else_ends
          return then_ivars if else_ends && !then_ends
          merged = {} of String => IR::Type
          then_ivars.each do |name, type|
            other = else_ivars[name]?
            merged[name] = union_types([type, other]) if other
          end
          merged
        end

        # True when the expression cannot fall through to the next statement.
        private def terminates?(expr : IR::Expr) : Bool
          case expr
          when IR::Return, IR::Raise
            true
          when IR::Call
            RAISES.includes?(expr.callee) || expr.return_type.normalize.is_a?(IR::Type::Bot)
          when IR::Seq
            expr.exprs.any? { |child| terminates?(child) }
          when IR::Branch
            terminates?(expr.then_branch) && terminates?(expr.else_branch)
          when IR::Rescue
            terminates?(expr.body) && terminates?(expr.rescue_body)
          when IR::Loop
            terminates?(expr.body)
          else
            false
          end
        end

        # A local assigned in a branch exists after it regardless: Ruby binds the
        # name for the whole method, and a branch that did not assign it leaves
        # nil.  So the merged type is the union of the branches, with nil for the
        # side that never ran.
        private def merge_locals(
          saved : Hash(String, IR::Type),
          branches : Array(Hash(String, IR::Type)),
        ) : Hash(String, IR::Type)
          merged = saved.dup
          branches.flat_map(&.keys).uniq!.each do |name|
            types = branches.map { |branch| branch[name]? || IR::Type::NilTy.new }
            merged[name] = union_types(types)
          end
          merged
        end

        # The union of what a name can hold.  Two collections of the same name are
        # one collection holding either side's elements, because a union of two
        # arrays would make every later call on it a dispatch failure.
        private def union_types(types : Array(IR::Type)) : IR::Type
          members = types.map(&.normalize)
          collection_union(members) || IR::Type::Union.new(members).normalize
        end

        private def collection_union(members : Array(IR::Type)) : IR::Type?
          first = members.first?
          return unless first.is_a?(IR::Type::Nominal)
          return unless members.all? { |member| member.is_a?(IR::Type::Nominal) && member.name == first.name }
          arity = first.args.size
          return if arity.zero?
          return unless members.all? { |member| member.as(IR::Type::Nominal).args.size == arity }
          args = (0...arity).map do |index|
            union_types(members.map { |member| member.as(IR::Type::Nominal).args[index] })
          end
          IR::Type::Nominal.new(first.name, args)
        end

        private def translate_else(node : IfNode) : IR::Expr
          else_node = node.else_node
          else_node ? translate_expr(else_node) : IR::Literal.new(nil)
        end

        # Refines the type of the tested local inside a branch.  The runtime
        # test guarantees the type, so the refinement is sound; assignments
        # made inside a branch are rolled back because they may not run.
        private def narrow(condition : IsANode, negated : Bool) : Nil
          subject = condition.subject
          case subject
          when VarNode
            current = @locals[subject.name]?
            return unless current
            @locals[subject.name] = negated ? without(current, condition.type) : condition.type
          when IvarReadNode
            current = ivar_known(subject.name)
            return unless current
            @ivar_narrowing[subject.name] = negated ? without(current, condition.type) : condition.type
          end
        end

        # A truthy test on a local shows what the branch can hold: the side
        # that runs when the test holds drops `nil`, and the other side keeps
        # only the falsy members.  Ruby has two of them, `nil` and `false`, and
        # the IR has no type for `true` alone, so `Bool` stays on both sides.
        # Anything else keeps its type: `Top` may hold either value, and a
        # method call in the condition is not a test the IR can model.
        # A condition narrows the slot it talks about: a plain local, a local
        # under `!` (the branch flips), or a zero-argument predicate call a
        # declaration types as `Bool` (`value.empty?`), which narrows its
        # receiver like `if value` would.
        private def narrow_truthy(condition : Node, holds : Bool) : Nil
          case condition
          when VarNode
            narrow_slot(condition.name, holds)
          when IvarReadNode
            narrow_ivar_slot(condition.name, holds)
          when CallNode
            if condition.name == "!" && condition.args.empty? && (inner = condition.receiver)
              narrow_truthy(inner, !holds)
            elsif (receiver = condition.receiver; (receiver.is_a?(VarNode) || receiver.is_a?(IvarReadNode)) && condition.args.empty? && predicate_call?(condition))
              narrow_receiver(receiver, holds)
            end
          end
        end

        private def narrow_receiver(receiver : Node, holds : Bool) : Nil
          case receiver
          when VarNode      then narrow_slot(receiver.name, holds)
          when IvarReadNode then narrow_ivar_slot(receiver.name, holds)
          end
        end

        private def narrow_slot(name : String, holds : Bool) : Nil
          current = @locals[name]?
          return unless current
          narrowed = holds ? truthy_type(current) : falsy_type(current)
          @locals[name] = narrowed if narrowed
        end

        private def narrow_ivar_slot(name : String, holds : Bool) : Nil
          current = ivar_known(name)
          return unless current
          narrowed = holds ? truthy_type(current) : falsy_type(current)
          @ivar_narrowing[name] = narrowed if narrowed
        end

        # The best type known for an instance variable: a narrowing from a
        # guard, a write in this method, or the class-wide table.
        private def ivar_known(name : String) : IR::Type?
          @ivar_narrowing[name]? || @ivars[name]? || class_ivar(name)
        end

        # A zero-argument call whose declaration says it returns `Bool` is a
        # truthiness test of its receiver, so the branch narrows the receiver.
        private def predicate_call?(node : CallNode) : Bool
          receiver = node.receiver
          current = case receiver
                    when VarNode      then @locals[receiver.name]?
                    when IvarReadNode then ivar_known(receiver.name)
                    end
          return false unless current
          owner = owner_of(current)
          return false unless owner
          result = @callee_types.try(&.lookup(owner, node.name, 0, false))
          result = @declarations.try(&.lookup(owner, node.name, false)).try(&.return_type) unless result
          return result.is_a?(IR::Type::BoolTy) if result
          primitive_predicate?(current, node.name)
        end

        # A predicate on a primitive the standard library defines (`String#empty?`,
        # `Array#any?`, ...) is a truthiness test even when no signature was given.
        PRIMITIVE_PREDICATES = Set{
          "empty?", "blank?", "any?", "all?", "none?", "nil?", "zero?", "positive?", "negative?",
          "include?", "key?", "member?", "has_key?", "even?", "odd?", "frozen?", "tainted?",
        }

        private def primitive_predicate?(type : IR::Type, method : String) : Bool
          return false unless PRIMITIVE_PREDICATES.includes?(method)
          normalized = type.normalize
          if normalized.is_a?(IR::Type::Union)
            kept = normalized.members.reject { |member| member.is_a?(IR::Type::NilTy) || member.is_a?(IR::Type::BoolTy) }
            return false unless kept.size == 1
            normalized = kept.first
          end
          normalized.is_a?(IR::Type::Nominal) || normalized.is_a?(IR::Type::StringTy) ||
            normalized.is_a?(IR::Type::IntTy) || normalized.is_a?(IR::Type::FloatTy) ||
            normalized.is_a?(IR::Type::SymbolTy)
        end

        # The class a predicate call addresses: a nilable local is tested on its
        # non-nil side, because calling a method on nil raises instead of
        # returning false.
        private def owner_of(type : IR::Type) : String?
          normalized = type.normalize
          if normalized.is_a?(IR::Type::Union)
            kept = normalized.members.reject { |member| member.is_a?(IR::Type::NilTy) || member.is_a?(IR::Type::BoolTy) }
            return if kept.size != 1
            normalized = kept.first
          end
          case normalized
          when IR::Type::Nominal  then normalized.name
          when IR::Type::StringTy then "String"
          when IR::Type::IntTy    then "Integer"
          when IR::Type::FloatTy  then "Float"
          when IR::Type::SymbolTy then "Symbol"
          end
        end

        private def truthy_type(type : IR::Type) : IR::Type?
          normalized = type.normalize
          return unless normalized.is_a?(IR::Type::Union)
          kept = normalized.members.reject(IR::Type::NilTy)
          return if kept.size == normalized.members.size || kept.empty?
          IR::Type::Union.new(kept).normalize
        end

        private def falsy_type(type : IR::Type) : IR::Type?
          normalized = type.normalize
          members = normalized.is_a?(IR::Type::Union) ? normalized.members : [normalized]
          kept = members.select do |member|
            member.is_a?(IR::Type::NilTy) || member.is_a?(IR::Type::BoolTy)
          end
          return if kept.size == members.size || kept.empty?
          IR::Type::Union.new(kept).normalize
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

        # A typed declaration says what the local holds from that point on.  A
        # name the translator already bound at another type is a contradiction,
        # not a refinement, so it is a cutoff rather than a guess.
        private def translate_type_decl(node : TypeDeclNode) : IR::Expr
          declared = node.declared_type.normalize
          current = @locals[node.name]?
          if current && current.normalize != declared
            raise Unsupported.new(
              IR::CutoffReason::UnsupportedSyntax,
              "type declaration for #{node.name} says #{declared.to_lean}, the local is #{current.to_lean}",
              node.span,
            )
          end
          @locals[node.name] = declared
          value = node.value.try { |child| translate_expr(child) }
          return IR::Literal.new(nil).with_span(node.span) unless value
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

        # Only a call can carry the promise, and only the outermost one: a
        # receiver or an argument is not what the body evaluates to.
        private def clear_tail(node : Node) : Nil
          @tail_call = false unless node.is_a?(CallNode)
        end

        private def translate_call(node : CallNode) : IR::Expr
          tail = @tail_call
          @tail_call = false
          receiver = node.receiver.try { |child| translate_expr(child) }
          args = node.args.map { |arg| translate_expr(arg) }
          record_call_site(node, receiver, args)
          call_purity = purity(node, receiver)
          # A pure or read-only call cannot change what an instance variable
          # holds; anything else may, so what was written before it is dropped.
          unless call_purity == IR::Purity::Pure || call_purity == IR::Purity::ReadOnly
            @ivars.clear
            @ivar_narrowing.clear
            @globals.clear
          end
          block = node.block
          return plain_call(node, receiver, args, call_purity, tail) unless block
          body = translate_block(block, node, receiver)
          IR::Call.new(
            callee(node, receiver),
            args + [body],
            block_return_type(node, receiver, body, tail),
            call_purity,
          ).with_span(node.span)
        end

        private def record_call_site(node : CallNode, receiver : IR::Expr?, args : Array(IR::Expr)) : Nil
          span = node.span
          return unless span
          self_receiver = node.receiver.nil? || node.receiver.is_a?(SelfNode)
          @call_sites << CallSite.new(
            @file,
            span.start_line,
            span.start_column,
            @symbol,
            @owner,
            @class_method,
            self_receiver,
            self_receiver ? nil : receiver.try(&.static_type.normalize),
            node.name,
            args.map(&.static_type.normalize),
            !node.block.nil?,
          )
        end

        private def plain_call(
          node : CallNode,
          receiver : IR::Expr?,
          args : Array(IR::Expr),
          call_purity : IR::Purity,
          tail : Bool,
        ) : IR::Expr
          result = call_return_type(node, receiver, args, tail)
          record_setter(node, args) if node.receiver.is_a?(SelfNode)
          result = record_write(node, receiver, args, result) if receiver
          IR::Call.new(
            callee(node, receiver),
            args,
            result,
            call_purity,
          ).with_span(node.span)
        end

        # `self.x = v` is the attribute's writer, so from here on the field is
        # what the value is.  The setter body, if the class has one, is a call
        # like any other and contributes nothing here; the value's own type is
        # the answer this method already knows.
        private def record_setter(node : CallNode, args : Array(IR::Expr)) : Nil
          return unless node.name.matches?(/\A[A-Za-z_]\w*=\z/) && args.size == 1
          type = args.first.static_type.normalize
          return if type.is_a?(IR::Type::Top)
          name = "@#{node.name.rchop('=')}"
          @ivars[name] = type
          @ivar_narrowing.delete(name)
        end

        # A write into a collection changes what it can hold.  Typing the write by
        # the value alone would let a later read claim the element type from
        # before the write, which the program can break: `a = [1]; a[0] = "x"`
        # leaves a string in an array that was said to hold integers.  The
        # collection keeps the union of what it held and what was written, so a
        # read after the write is the wider answer and not a wrong one.
        private def record_write(
          node : CallNode,
          receiver : IR::Expr,
          args : Array(IR::Expr),
          result : IR::Type,
        ) : IR::Type
          return result unless WRITES.includes?(node.name)
          found = widened_write(node, receiver, args)
          return result unless found
          chain, current, widened = found
          report_shape_write(chain.first, current, widened, node)
          store_slot(chain.first, rewrite_chain(slot_type(chain.first) || current, widened, chain[1..]))
          node.name == "[]=" || node.name == "store" ? result : widened
        end

        # The chain a write reaches and the collection type it widens to, or nil
        # when the write says nothing about what the collection holds.
        private def widened_write(
          node : CallNode,
          receiver : IR::Expr,
          args : Array(IR::Expr),
        ) : Tuple(Array(Node), IR::Type::Nominal, IR::Type::Nominal)?
          chain = write_chain(node)
          return unless chain
          element = written_element(node.name, args)
          # An untyped value says nothing about what the collection holds, and a
          # later read must not keep the narrower type and call it a proof.
          return unless element
          return if element.is_a?(IR::Type::Top)
          key = written_key(node.name, args)
          current = collection_type(receiver.static_type.normalize) ||
                    inferred_chain_collection(node, chain, key)
          return unless current && COLLECTIONS.includes?(current.name)
          return if current.name == "String"
          widened = widened_collection(current, element, key)
          return unless widened
          {chain, current, widened}
        end

        # A write through a read whose type is unknown still tells us what the
        # collection at that key becomes: the write's key decides hash or list,
        # and the collection started empty from the type system's point of view.
        private def inferred_chain_collection(node : CallNode, chain : Array(Node), key : IR::Type?) : IR::Type::Nominal?
          return unless chain.size > 1
          if key.is_a?(IR::Type::IntTy) && (node.name == "[]=" || node.name == "store")
            return IR::Type::Nominal.new("Array", [] of IR::Type)
          end
          return unless node.name == "[]=" || node.name == "store" || node.name == "<<"
          IR::Type::Nominal.new("Hash", [] of IR::Type)
        end

        # A declared parameter is a promise about what the collection holds.
        # Widening it is sound for the body, but it means the promise is false,
        # which no verdict would otherwise show when the method does not return
        # the collection.
        private def report_shape_write(slot : Node, current : IR::Type, widened : IR::Type, node : CallNode) : Nil
          return unless slot.is_a?(VarNode) && @declared_locals.includes?(slot.name)
          return if current == widened
          @cutoffs << IR::CutoffEvent.new(
            IR::CutoffReason::DeclaredShape, @symbol,
            "write widens declared #{slot.name} from #{current.to_lean} to #{widened.to_lean}", node.span,
          )
        end

        private def slot_type(slot : Node) : IR::Type?
          case slot
          when VarNode      then @locals[slot.name]?
          when IvarReadNode then @ivar_narrowing[slot.name]? || @ivars[slot.name]?
          end
        end

        # A read of a hash key is `T | Nil`, and a write through that read is
        # still a write to the hash when it is there.  A union with more than one
        # non-nil member says nothing about which collection was written.
        private def collection_type(type : IR::Type) : IR::Type::Nominal?
          return type if type.is_a?(IR::Type::Nominal)
          return unless type.is_a?(IR::Type::Union)
          members = type.members.reject(IR::Type::NilTy)
          only = members.first?
          only if members.size == 1 && only.is_a?(IR::Type::Nominal)
        end

        # The slots a write reaches: the base variable or ivar and every `[]`
        # step between it and the write, outermost last.  A call on something
        # that is not a slot, such as `obj.items[:k] = v`, stays an accepted
        # limit.
        private def write_chain(node : CallNode) : Array(Node)?
          chain = [] of Node
          cursor : Node? = node.receiver
          while cursor.is_a?(CallNode) && cursor.name == "[]" && cursor.receiver && cursor.args.size == 1
            chain << cursor
            cursor = cursor.receiver
          end
          return unless cursor.is_a?(VarNode) || cursor.is_a?(IvarReadNode)
          chain << cursor
          chain.reverse!
        end

        # Rebuilds the collection type after a write at the end of the chain:
        # descend into the hash value at each literal index, replace the leaf
        # with the widened type, and put each level back together.
        private def rewrite_chain(base : IR::Type, widened : IR::Type::Nominal, steps : Array(Node)) : IR::Type
          return widened if steps.empty?
          step = steps.first
          return base unless base.is_a?(IR::Type::Nominal) && base.name == "Hash" && step.is_a?(CallNode)
          key = step.args.first?.try { |arg| arg.is_a?(LitNode) ? IR::Literal.new(arg.value).static_type.normalize : nil }
          return base unless key
          keys = hash_key_or_nil(base) || key
          value = hash_value_or_nil(base)
          return IR::Type::Nominal.new("Hash", [keys, widened]) unless value
          inner = rewrite_chain(value, widened, steps[1..])
          return base if inner == value
          IR::Type::Nominal.new("Hash", [keys, inner])
        end

        private def store_slot(slot : Node, type : IR::Type) : Nil
          case slot
          when VarNode then @locals[slot.name] = type
          when IvarReadNode
            @ivars[slot.name] = type
            @ivar_narrowing.delete(slot.name)
          end
        end

        # A write widens the same collection with the value and, for a hash, with
        # the key.  Nothing is widened when the answer would be `Top`: a slot the
        # method knew nothing about stays unknown instead of becoming a claim.
        private def widened_collection(
          current : IR::Type::Nominal,
          element : IR::Type,
          key : IR::Type?,
        ) : IR::Type::Nominal?
          if current.name == "Hash"
            value = widen_element(hash_value_or_nil(current), element)
            return if value.is_a?(IR::Type::Top)
            keys = key.nil? ? hash_key_or_nil(current) : widen_element(hash_key_or_nil(current), key)
            return keys ? IR::Type::Nominal.new("Hash", [keys, value]) : IR::Type::Nominal.new("Hash", [value])
          end
          merged = widen_element(current.args.first?, element)
          return if merged.is_a?(IR::Type::Top)
          IR::Type::Nominal.new(current.name, [merged])
        end

        # A collection the literal left empty says nothing yet, so the first write
        # decides what it holds.  A parameter already known to hold anything
        # (`Top`) stays unknown rather than becoming the narrower new answer.
        private def widen_element(old : IR::Type?, new_element : IR::Type) : IR::Type
          return new_element unless old
          return old if old.is_a?(IR::Type::Top)
          IR::Type::Union.new([old, new_element]).normalize
        end

        # What a `[]=`/`store` write adds as a key.  `a[i]` on a list is an index,
        # so it says nothing about a key.
        private def written_key(name : String, args : Array(IR::Expr)) : IR::Type?
          return unless name == "[]=" || name == "store"
          args.first?.try(&.static_type.normalize)
        end

        # What a write puts in: the last argument, except that `concat` takes a
        # collection and puts its elements in.
        private def written_element(name : String, args : Array(IR::Expr)) : IR::Type?
          last = args.last?
          return unless last
          name == "concat" ? element_of(last.static_type.normalize) : last.static_type.normalize
        end

        # The block runs with its parameters bound, so its body is translated
        # rather than skipped.  It may run any number of times, including none,
        # so a local it assigns afterwards holds either the old type or the new
        # one, and its own parameters never leak into the method.
        private def translate_block(block : BlockNode, node : CallNode, receiver : IR::Expr?) : IR::Expr
          saved = @locals.dup
          block_param_types(node.name, receiver.try(&.static_type.normalize), block.params.size).each_with_index do |type, index|
            name = block.params[index]?
            @locals[name] = type if name
          end
          body = translate_expr(block.body)
          saved.each do |name, before|
            next if block.params.includes?(name)
            after = @locals[name]?
            @locals[name] = union_types([before, after]) if after
          end
          block.params.each do |name|
            if before = saved[name]?
              @locals[name] = before
            else
              @locals.delete(name)
            end
          end
          body
        end

        # What a block parameter binds comes from the callee and the receiver:
        # `[1, 2].each { |x| }` binds an `Int`, `"ab".each_char { |c| }` a
        # `String`, and anything unrecognised binds nothing at all, so the
        # parameter is `Top` and the body says nothing it cannot support.
        private def block_param_types(name : String, type : IR::Type?, count : Int32) : Array(IR::Type)
          return [] of IR::Type if count.zero?
          hash_block_params(name, type, count) ||
            tuple_block_params(name, type, count) ||
            element_block_params(name, type, count)
        end

        # A block over an array of pairs destructures each pair: the two
        # parameters of `pairs.each { |k, v| }` bind the two elements, not the
        # pair twice.  With an index parameter the second binding is the index.
        private def tuple_block_params(name : String, type : IR::Type?, count : Int32) : Array(IR::Type)?
          return if count == 1 || name == "each_with_index" || name == "with_index"
          return unless type.is_a?(IR::Type::Nominal) && type.name != "Hash"
          destructured_element_types(collection_element(type), count)
        end

        # A block with several parameters destructures an element that is an
        # array.  A tuple has fixed members: each parameter takes the member at
        # its position and anything past the end is nil, including when a member
        # is itself a tuple or array.  An inner `Array(T)` can be shorter than
        # the parameter list, so every position is `T` or nil.  A union
        # destructures each member.  Anything else stays unknown.
        private def destructured_element_types(element : IR::Type, count : Int32) : Array(IR::Type)?
          case element
          when IR::Type::Tuple
            tuple_types(element, count)
          when IR::Type::Union
            union_types_at(element, count)
          when IR::Type::Nominal
            nominal_types_at(element, count)
          when IR::Type::NilTy, IR::Type::BoolTy, IR::Type::IntTy, IR::Type::FloatTy, IR::Type::StringTy, IR::Type::SymbolTy
            Array(IR::Type).new(count) { |index| index.zero? ? element : IR::Type::NilTy.new }
          end
        end

        private def tuple_types(element : IR::Type::Tuple, count : Int32) : Array(IR::Type)
          positional_types(element.elems, count)
        end

        private def positional_types(elems : Array(IR::Type), count : Int32) : Array(IR::Type)
          Array(IR::Type).new(count) do |index|
            index < elems.size ? elems[index] : IR::Type::NilTy.new
          end
        end

        private def union_types_at(element : IR::Type::Union, count : Int32) : Array(IR::Type)?
          parts = [] of Array(IR::Type)
          element.members.each do |member|
            part = destructured_element_types(member, count)
            return unless part
            parts << part
          end
          Array(IR::Type).new(count) { |index| union_types(parts.map { |part| part[index] }) }
        end

        # A hash is yielded as a key/value pair, never destructured from
        # `to_ary`.  An array destructures its elements.  A tuple keeps its
        # members by position even when a frontend spells it as a nominal.
        # Any other nominal destructures only through a known `to_ary`.
        private def nominal_types_at(element : IR::Type::Nominal, count : Int32) : Array(IR::Type)?
          case element.name
          when "Array"
            return unless element.args.size == 1
            inner = union_types([element.args.first, IR::Type::NilTy.new])
            Array(IR::Type).new(count) { inner }
          when "Hash"
            Array(IR::Type).new(count) { |index| index.zero? ? element : IR::Type::NilTy.new }
          when "Tuple"
            positional_types(element.args, count)
          else
            to_ary_types(element.name, count)
          end
        end

        # A nominal that is not an array, hash or tuple destructures through
        # `to_ary` only when a same-file or declared method has a known return
        # type that is itself an Array or Tuple.  A union, an unparameterised
        # Array or any other return type stays unknown: a `to_ary` returning
        # `nil` leaves the receiver as the yielded value.
        private def to_ary_types(owner : String, count : Int32) : Array(IR::Type)?
          return_type = to_ary_return(owner)
          return unless return_type
          case return_type
          when IR::Type::Tuple
            tuple_types(return_type, count)
          when IR::Type::Nominal
            if return_type.name == "Tuple"
              positional_types(return_type.args, count)
            elsif return_type.name == "Array" && return_type.args.size == 1
              nominal_types_at(return_type, count)
            end
          end
        end

        private def to_ary_return(owner : String) : IR::Type?
          if declaration = @declarations.try(&.lookup(owner, "to_ary", false))
            if declaration.params.empty? && declaration.bindable?
              record_declaration_use(declaration)
              return declaration.return_type.normalize
            end
          end
          if declared = @callee_types.try(&.declared_return(owner, "to_ary", 0, false))
            return declared.normalize
          end
          @callee_types.try(&.lookup(owner, "to_ary", 0, false)).try(&.normalize)
        end

        # A hash yields a pair to the blocks that walk it: `h.each { |k, v| }`
        # binds the key and then the value, `h.each_key { |k| }` only the key.
        # One parameter named for a pair receives the pair itself, and any
        # parameter past the method's yield is nil.
        private def hash_block_params(name : String, type : IR::Type?, count : Int32) : Array(IR::Type)?
          return unless type.is_a?(IR::Type::Nominal) && type.name == "Hash"
          return padded_hash_types([hash_key(type)], count) if KEY_ONLY.includes?(name)
          return padded_hash_types([hash_value(type)], count) if VALUE_ONLY.includes?(name)
          if name == "each_with_index"
            return padded_hash_types([pair_type(type), IR::Type::IntTy.new], count)
          end
          if name == "each_with_object"
            return padded_hash_types([pair_type(type), IR::Type::Top.new], count)
          end
          return unless PAIRS.includes?(name)
          return [pair_type(type)] of IR::Type if count == 1
          padded_hash_types([hash_key(type), hash_value(type)], count)
        end

        private def padded_hash_types(types : Array(IR::Type), count : Int32) : Array(IR::Type)
          Array(IR::Type).new(count) do |index|
            index < types.size ? types[index] : IR::Type::NilTy.new
          end
        end

        private def element_block_params(name : String, type : IR::Type?, count : Int32) : Array(IR::Type)
          first = block_param_type(name, type)
          return [first] if count == 1
          if name == "each_with_index" || name == "with_index"
            return Array(IR::Type).new(count) do |index|
              index.zero? ? first : (index == 1 ? IR::Type::IntTy.new : IR::Type::NilTy.new)
            end
          end
          # A block with several parameters may receive a destructured array or
          # a plain value, so no parameter can take the element's type.
          Array(IR::Type).new(count) { IR::Type::Top.new }
        end

        private def block_param_type(name : String, type : IR::Type?) : IR::Type
          case type
          when IR::Type::Nominal
            # A hash's known block shapes are answered by `hash_block_params`;
            # any other method on it yields something its element type does not
            # describe.
            return IR::Type::Top.new if type.name == "Hash"
            collection_element(type)
          when IR::Type::IntTy
            %w[times upto downto step].includes?(name) ? IR::Type::IntTy.new : IR::Type::Top.new
          when IR::Type::StringTy
            %w[each_line each_char each_byte each_grapheme_cluster].includes?(name) ? IR::Type::StringTy.new : IR::Type::Top.new
          else
            IR::Type::Top.new
          end
        end

        private def collection_element(type : IR::Type::Nominal) : IR::Type
          type.name == "Hash" ? hash_value(type) : (type.args.first? || IR::Type::Top.new)
        end

        # The result of a block call comes from the callee, not from the block:
        # `each` and `select` return the receiver, `map` an array of what the
        # block produced.  Anything not listed here falls back to the ordinary
        # call rules, so the block costs nothing it cannot support.
        private def block_return_type(node : CallNode, receiver : IR::Expr?, body : IR::Expr, tail : Bool) : IR::Type
          type = receiver.try(&.static_type.normalize)
          resolved = type.try { |known| block_type_of(known, node.name, body) }
          resolved || call_return_type(node, receiver, [body], tail)
        end

        private def block_type_of(type : IR::Type, name : String, body : IR::Expr) : IR::Type?
          case type
          when IR::Type::Nominal
            case type.name
            when "Array" then array_block_type(type, name, body)
            when "Hash"  then hash_block_type(type, name, body)
            when "Range"
              return type if %w[each step].includes?(name)
              collect_array(name, body)
            end
          when IR::Type::IntTy
            %w[times upto downto step].includes?(name) ? type : nil
          when IR::Type::StringTy
            %w[each_line each_char each_byte each_grapheme_cluster].includes?(name) ? type : nil
          end
        end

        private def array_block_type(type : IR::Type::Nominal, name : String, body : IR::Expr) : IR::Type?
          return type if %w[each each_with_index each_entry reverse_each select reject filter sort sort_by uniq].includes?(name)
          return IR::Type::Union.new([collection_element(type), IR::Type::NilTy.new]) if %w[find detect].includes?(name)
          return IR::Type::Nominal.new("Array") if %w[flat_map filter_map].includes?(name)
          collect_array(name, body)
        end

        private def hash_block_type(type : IR::Type::Nominal, name : String, body : IR::Expr) : IR::Type?
          if %w[each each_pair each_key each_value each_with_index select select! reject reject! filter filter! delete_if keep_if].includes?(name)
            return type
          end
          collect_array(name, body)
        end

        # `map` and its aliases return an array of what the block produced, so
        # the element type is the block's own type.
        private def collect_array(name : String, body : IR::Expr) : IR::Type?
          return unless %w[map collect map!].includes?(name)
          element = body.static_type.normalize
          return IR::Type::Nominal.new("Array") if element.is_a?(IR::Type::Top)
          IR::Type::Nominal.new("Array", [element])
        end

        private def translate_ivar_read(node : IvarReadNode) : IR::Expr
          type = @ivar_narrowing[node.name]? || @ivars[node.name]? || class_ivar(node.name) || IR::Type::Top.new
          record_assumption("inference", "ivar #{node.name} : #{type.normalize.to_lean}") unless type.normalize.is_a?(IR::Type::Top)
          IR::IvarRead.new(node.name, type).with_span(node.span)
        end

        # A constant written at file level has one value, so its type is known.
        # That the value survives until the read is not proved here: it becomes
        # a named premise of the generated theorem instead of a silent guess.
        private def translate_constant_read(node : ConstantReadNode) : IR::Expr
          if @class_names.includes?(node.name) || @class_constants.includes?(node.name)
            return IR::Var.new(node.name, IR::Type::Nominal.new(node.name)).with_span(node.span)
          end
          type = @constants[node.name]?
          unless type
            @unresolved_constants << node.name
            return IR::ConstantRead.new(node.name, IR::Type::Top.new).with_span(node.span)
          end
          premise(type, node.name)
          record_assumption("inference", "constant #{node.name} : #{type.normalize.to_lean}")
          IR::ConstantRead.new(node.name, type.normalize).with_span(node.span)
        end

        private def premise(type : IR::Type, name : String) : Nil
          # Nothing is claimed when nothing is known: "this constant holds
          # something" is not a premise worth carrying into a theorem.
          return if type.normalize.is_a?(IR::Type::Top)
          # A constant that holds a class holds the class itself, not an
          # instance of it, and the type language has no name for a class
          # object. The claim would be false, so it is not made.
          return if @class_constants.includes?(name) || @class_names.includes?(name)
          proposition = %(Tartan.ConstantValue #{name.inspect} (#{type.normalize.to_lean}))
          return if @hypotheses.any? { |hypothesis| hypothesis.lean_prop == proposition }
          contract = "constant #{name} -> #{type.normalize.to_lean}"
          @hypotheses << IR::Hypothesis.new(@provider, name, contract, proposition)
        end

        # A constant assigned inside a method is a reassignment: the file-level
        # value is not what the read sees, so the method stays a cutoff.
        private def constant_inside_method(node : ConstantWriteNode) : Unsupported
          Unsupported.new(
            IR::CutoffReason::UnsupportedSyntax,
            "constant #{node.name} is assigned inside a method",
            node.span,
          )
        end

        private def translate_global_read(node : GlobalReadNode) : IR::Expr
          name = global_name(node.name)
          IR::GlobalRead.new(name, @globals[name]? || @shared_globals.try(&.[name]?) || IR::Type::Top.new).with_span(node.span)
        end

        private def translate_global_write(node : GlobalWriteNode) : IR::Expr
          name = global_name(node.name)
          value = translate_expr(node.value)
          @globals[name] = value.static_type.normalize
          IR::GlobalWrite.new(name, value).with_span(node.span)
        end

        # `alias $new $old` names the same global twice, so both names read and
        # write one slot.  The guard stops an alias chain that loops back.
        private def global_name(name : String) : String
          seen = Set(String).new
          while (target = @global_aliases[name]?) && seen.add?(name)
            name = target
          end
          name
        end

        # `@x ||= v` keeps the old value or the new one, so the slot afterwards
        # holds their union; `@x += v` holds what the operator returns.  The read
        # is the expression a plain read would produce, so a slot this method has
        # not written reads as `Top` here too.
        private def translate_op_assign(node : OpAssignNode) : IR::Expr
          read = op_assign_read(node)
          value = translate_expr(node.value)
          if operator = node.operator
            return op_assign_write(node, operator_assign(read, operator, value))
          end
          old = read.static_type.normalize
          # `x ||= v` runs v only when x is nil or false.  A slot known to be
          # nil holds v afterwards, not nil | v, and a slot that may hold
          # something else keeps only the truthy side of the old value.
          return op_assign_write(node, value) if node.kind.or? && old.is_a?(IR::Type::NilTy)
          narrowed = node.kind.operator? ? read : narrowed_op_assign_read(read, node.kind)
          op_assign_write(node, IR::Phi.new(node.name, [narrowed, value]).with_span(node.span))
        end

        # `||=` and `&&=` keep opposite sides of the old value: one keeps what
        # runs when the old value is truthy, the other what runs when it is not.
        # The narrowed read keeps the slot's kind so the IR shape stays the same.
        private def narrowed_op_assign_read(read : IR::Expr, kind : OpAssignNode::Kind) : IR::Expr
          narrowed = kind.or? ? truthy_type(read.static_type) : falsy_type(read.static_type)
          return read unless narrowed
          case read
          when IR::Var        then IR::Var.new(read.name, narrowed)
          when IR::IvarRead   then IR::IvarRead.new(read.name, narrowed)
          when IR::GlobalRead then IR::GlobalRead.new(read.name, narrowed)
          else                     read
          end
        end

        private def op_assign_read(node : OpAssignNode) : IR::Expr
          case node.target
          when .ivar?
            IR::IvarRead.new(node.name, @ivar_narrowing[node.name]? || @ivars[node.name]? || class_ivar(node.name) || IR::Type::Top.new)
          when .global?
            name = global_name(node.name)
            IR::GlobalRead.new(name, @globals[name]? || @shared_globals.try(&.[name]?) || IR::Type::Top.new)
          else
            IR::Var.new(node.name, @locals[node.name]? || IR::Type::Top.new)
          end.with_span(node.span)
        end

        private def op_assign_write(node : OpAssignNode, value : IR::Expr) : IR::Expr
          type = value.static_type.normalize
          case node.target
          when .ivar?
            @ivars[node.name] = type
            @ivar_narrowing.delete(node.name)
            IR::IvarWrite.new(node.name, value)
          when .global?
            name = global_name(node.name)
            @globals[name] = type
            IR::GlobalWrite.new(name, value)
          else
            @locals[node.name] = type
            IR::Assign.new(node.name, value)
          end.with_span(node.span)
        end

        # `@x += v` is `@x = @x + v`, so it is the call a plain `@x + v` would be.
        # An operator nobody typed leaves the slot with what it held, which for an
        # unknown slot is unknown; nothing is claimed about it.
        private def operator_assign(read : IR::Expr, operator : String, value : IR::Expr) : IR::Expr
          old = read.static_type.normalize
          return read if old.is_a?(IR::Type::Top)
          result = resolve_return(old, operator, 1, true)
          return read unless result
          IR::Call.new("#{label(old)}##{operator}", [value], result.normalize, IR::Purity::Pure)
        end

        # `a, b = 1, 2` binds each name to a part of one value.  The parts are not
        # tracked positionally, so every name gets the element type of the value:
        # the type of a name is what could be in it, not which slot it took.
        private def translate_multi_assign(node : MultiAssignNode) : IR::Expr
          value = translate_expr(node.value)
          element = element_of(value.static_type.normalize)
          positional = positional_types(value, node.names.size)
          writes = node.names.map_with_index do |name, index|
            @locals[name] = positional.try(&.[index]?) || element
            IR::Assign.new(name, value).with_span(node.span).as(IR::Expr)
          end
          return IR::Literal.new(nil).with_span(node.span) if writes.empty?
          IR::Seq.new(writes).with_span(node.span)
        end

        # `a, b = 1, "two"` has one type per position when the right side is a
        # list literal of the same length.  Any other right side keeps the
        # element type for every name.
        private def positional_types(value : IR::Expr, count : Int32) : Array(IR::Type)?
          return unless value.is_a?(IR::Call) && value.callee == "Array"
          return unless value.args.size == count
          value.args.map(&.static_type.normalize)
        end

        # The element of a collection is its last type argument: an `Array` has
        # one, a `Hash` a key and then a value.
        private def element_of(type : IR::Type) : IR::Type
          return type if type.is_a?(IR::Type::StringTy)
          return IR::Type::Top.new unless type.is_a?(IR::Type::Nominal)
          type.args.last? || IR::Type::Top.new
        end

        # A hash carries the type of its keys and, after them, of its values.  A
        # hash with a single argument is the older shape, where only the value
        # was known.
        private def hash_value(type : IR::Type::Nominal) : IR::Type
          hash_value_or_nil(type) || IR::Type::Top.new
        end

        private def hash_key(type : IR::Type::Nominal) : IR::Type
          hash_key_or_nil(type) || IR::Type::Top.new
        end

        private def hash_value_or_nil(type : IR::Type::Nominal) : IR::Type?
          type.args.size > 1 ? type.args[1]? : type.args.first?
        end

        private def hash_key_or_nil(type : IR::Type::Nominal) : IR::Type?
          return unless type.args.size > 1
          type.args.first?
        end

        private def pair_type(type : IR::Type::Nominal) : IR::Type
          IR::Type::Tuple.new([hash_key(type), hash_value(type)])
        end

        # A collection with a parameter, or the same collection without one when
        # the element is unknown.
        private def parameterised(name : String, element : IR::Type) : IR::Type
          return IR::Type::Nominal.new(name) if element.is_a?(IR::Type::Top)
          IR::Type::Nominal.new(name, [element])
        end

        private def translate_ivar_write(node : IvarWriteNode) : IR::Expr
          value = translate_expr(node.value)
          @ivars[node.name] = value.static_type.normalize
          @ivar_narrowing.delete(node.name)
          IR::IvarWrite.new(node.name, value).with_span(node.span)
        end

        private def callee(node : CallNode, receiver : IR::Expr?) : String
          return node.name unless receiver
          return node.name if node.receiver.is_a?(SelfNode)
          "#{label(receiver.static_type.normalize)}##{node.name}"
        end

        # `self` is the object the method was called on, so its type is the
        # class the method belongs to.
        private def self_value(node : SelfNode) : IR::Expr
          IR::Var.new("self", owner_type).with_span(node.span)
        end

        private def call_return_type(
          node : CallNode,
          receiver : IR::Expr?,
          args : Array(IR::Expr),
          tail : Bool = false,
        ) : IR::Type
          return same_class_call(node, tail) if receiver.nil? || node.receiver.is_a?(SelfNode)
          if built = constructed(node, receiver)
            return built
          end
          resolved = argument_return(node, receiver, args) ||
                     missing_key(receiver, node, args) ||
                     resolve_return(receiver.static_type.normalize, node.name, node.args.size, true)
          if resolved
            hypothesize_trust(receiver, node, resolved)
            return resolved
          end
          unresolved_return(node, receiver, tail)
        end

        # A key the hash cannot hold finds nothing: `{a: 1}["x"]` is `nil`, not an
        # integer that may be there.  The check answers only when the two types
        # are disjoint, so a wider argument keeps the ordinary answer.
        private def missing_key(receiver : IR::Expr, node : CallNode, args : Array(IR::Expr)) : IR::Type?
          return unless node.name == "[]" || node.name == "dig"
          type = receiver.static_type.normalize
          return unless type.is_a?(IR::Type::Nominal) && type.name == "Hash"
          key = hash_key_or_nil(type)
          argument = args.first?.try(&.static_type.normalize)
          return unless key && argument
          IR::Type::NilTy.new unless covers?(key, argument)
        end

        # Whether the hash could hold a key of this type.  `Top` on either side
        # says nothing, so it could; a union is covered when every one of its
        # members is; a name covers any value of that name.
        private def covers?(key : IR::Type, argument : IR::Type) : Bool
          return true if key.is_a?(IR::Type::Top) || argument.is_a?(IR::Type::Top)
          return argument.members.all? { |member| covers?(key, member) } if argument.is_a?(IR::Type::Union)
          return key.members.any? { |member| covers?(member, argument) } if key.is_a?(IR::Type::Union)
          return key.name == argument.name if key.is_a?(IR::Type::Nominal) && argument.is_a?(IR::Type::Nominal)
          key.to_lean == argument.to_lean
        end

        # `Foo.new` is an instance of `Foo`.  Ruby allows a class to replace
        # `new`, so this is a stated assumption rather than a fact, and it only
        # applies to a name the file does not type as something else.  When the
        # file does type it — `def self.new` — that answer is the fact and it
        # wins, because `new` may return anything at all.
        private def constructed(node : CallNode, receiver : IR::Expr) : IR::Type?
          return unless node.name == "new"
          name = case reference = node.receiver
                 when ConstantReadNode then reference.name
                 when ConstantPathNode then reference.path
                 end
          return unless name
          known = receiver.static_type.normalize
          return unless known.is_a?(IR::Type::Top) || known.is_a?(IR::Type::Nominal)
          @callee_types.try(&.lookup(name, "new", node.args.size, true)) || IR::Type::Nominal.new(name)
        end

        # A call whose result comes from its argument rather than from the
        # receiver.  `a[i] = v` evaluates to `v`, and pushing onto a collection
        # returns the collection.
        private def argument_return(node : CallNode, receiver : IR::Expr, args : Array(IR::Expr)) : IR::Type?
          type = receiver.static_type.normalize
          case node.name
          when "[]="
            # `a[i] = v` evaluates to the value assigned, whatever `a` is.
            args.last?.try(&.static_type.normalize)
          when "store"
            args.last?.try(&.static_type.normalize) if collection?(type)
          when "<<", "push", "unshift", "append", "prepend", "concat"
            type if collection?(type)
          end
        end

        private def collection?(type : IR::Type) : Bool
          return true if type.is_a?(IR::Type::StringTy)
          type.is_a?(IR::Type::Nominal) && COLLECTIONS.includes?(type.name)
        end

        # A call without a receiver, or one on `self`, is a call into the class
        # the method belongs to, so both resolve the same way.
        private def same_class_call(node : CallNode, tail : Bool = false) : IR::Type
          resolved = callee_return(node.name, node.args.size, @class_method)
          return resolved if resolved
          # `raise` never returns a value, and `Bot` is the type with none.
          return IR::Type::Bot.new if node.name == "raise"
          unresolved_return(node, nil, tail)
        end

        # A call without a receiver reaches this file's methods and the imported
        # signatures before it becomes an assumption.  A declared signature wins
        # over a computed type: it is a promise from outside, and the point of
        # importing it is to check the body against it.
        private def callee_return(name : String, arity : Int32, class_method : Bool) : IR::Type?
          declared = declared_return(name, arity, class_method)
          # A contract is written against a name, and an alias is a second name
          # for a body proved under the target, so the target's declared
          # signature answers for the alias before anything is inferred.
          if declared.nil? && (target = @callee_types.try(&.resolve_alias(@owner, name, class_method)))
            declared = declared_return(target, arity, class_method)
          end
          declared || @callee_types.try(&.lookup(@owner, name, arity, class_method))
        end

        # A signature imported from elsewhere, from the symbol table or from a
        # declarations document.  Nothing is inferred here.
        private def declared_return(name : String, arity : Int32, class_method : Bool) : IR::Type?
          signature = @table.lookup(name, arity)
          return signature.return_type if signature
          @declarations.try(&.lookup(@owner, name, class_method)).try(&.return_type)
        end

        # A receiver of unknown type is a genuine dispatch failure; anything
        # else becomes a premise instead of a silent `Top` (ADR 0002).
        private def unresolved_return(node : CallNode, receiver : IR::Expr?, tail : Bool = false) : IR::Type
          if receiver && receiver.static_type.normalize.is_a?(IR::Type::Top)
            cutoff(node, receiver)
            return IR::Type::Top.new
          end
          # The body's own call stands in for the result, so the promise of the
          # signature is a third source of information next to a contract and a
          # type computed from this file.  Any other call is a step towards that
          # result: its type is not the method's to know, so assuming the
          # promise there stated something false about the callee (`is_a?`
          # returning the method's own String) and named a receiver that cannot
          # exist.  Nothing is known, so it stays a cutoff.
          if tail && (assumed = @declared)
            hypothesize(node, receiver, assumed)
            return assumed
          end
          cutoff(node, receiver)
          IR::Type::Top.new
        end

        # A contract marked `trust: hypothesis` supplies the return type but the
        # claim stays open, so it becomes a premise rather than part of the TCB.
        private def hypothesize_trust(receiver : IR::Expr, node : CallNode, type : IR::Type) : Nil
          name = receiver_name(receiver.static_type.normalize)
          return unless name
          entry = @contracts.lookup(name, node.name, node.args.size)
          return unless entry && entry.trust == "hypothesis"
          symbol = callee(node, receiver)
          contract = "#{symbol}(#{entry.params.join(", ")}) -> #{type.normalize.to_lean}"
          proposition = %(Tartan.CallTyping #{symbol.inspect} (#{type.normalize.to_lean}))
          @hypotheses << IR::Hypothesis.new(@provider, symbol, contract, proposition)
        end

        # Record the call as a `Prop` premise of the generated theorem.  The
        # assumed type is `Top` because nothing about the result is known; the
        # verdict becomes conditional, which is the honest reading.
        private def hypothesize(node : CallNode, receiver : IR::Expr?, assumed : IR::Type) : Nil
          symbol = callee(node, receiver)
          contract = "#{symbol} -> #{assumed.normalize.to_lean}"
          proposition = %(Tartan.CallTyping #{symbol.inspect} (#{assumed.normalize.to_lean}))
          @hypotheses << IR::Hypothesis.new(@provider, symbol, contract, proposition)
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
          return IR::Purity::Stateful unless receiver
          return IR::Purity::Pure if resolve_return(receiver.static_type.normalize, node.name, node.args.size)
          IR::Purity::Opaque
        end

        # `self` means the class the method belongs to, which is known once
        # the method is in hand; a top-level method has no receiver class.
        OWNER_PRIMITIVES = {
          "Integer"    => IR::Type::IntTy.new,
          "Float"      => IR::Type::FloatTy.new,
          "String"     => IR::Type::StringTy.new,
          "Symbol"     => IR::Type::SymbolTy.new,
          "NilClass"   => IR::Type::NilTy.new,
          "TrueClass"  => IR::Type::BoolTy.new,
          "FalseClass" => IR::Type::BoolTy.new,
        }

        private def owner_type : IR::Type
          owner = @owner || "Object"
          OWNER_PRIMITIVES[owner]? || IR::Type::Nominal.new(owner)
        end

        private def resolve_self(type : IR::Type) : IR::Type
          return type unless type.is_a?(IR::Type::SelfTy)
          owner_type
        end

        # Resolution order: the declarative contract set, then the structural
        # rules whose result depends on a type argument, then union agreement.
        private def resolve_return(type : IR::Type, name : String, arity : Int32, record : Bool = false) : IR::Type?
          return union_return(type, name, arity, record) if type.is_a?(IR::Type::Union)
          if receiver = receiver_name(type)
            entry = @contracts.lookup(receiver, name, arity)
            if entry
              record_assumption("contract", "#{receiver}##{name}/#{arity}") if record
              return resolve_self(entry.return_type)
            end
            if type.is_a?(IR::Type::Nominal)
              if signature = @declarations.try(&.lookup(receiver, name, false))
                record_declaration_use(signature) if record
                return resolve_self(signature.return_type)
              end
            end
          end
          container_return(type, name, arity)
        end

        private def record_declaration_use(signature : Contracts::Declarations::Signature) : Nil
          if external_declarations?
            record_external_declaration(signature)
          else
            record_assumption("declaration", "#{signature.symbol}/#{signature.params.size}")
          end
        end

        private def receiver_name(type : IR::Type) : String?
          case type
          when IR::Type::IntTy    then "Int"
          when IR::Type::FloatTy  then "Float"
          when IR::Type::StringTy then "String"
          when IR::Type::BoolTy   then "Bool"
          when IR::Type::SymbolTy then "Symbol"
          when IR::Type::NilTy    then "Nil"
          when IR::Type::Nominal  then type.name
          end
        end

        # A container's methods answer from its type argument rather than from
        # the contract set: the element read out of an `Array(Int)` is an `Int`
        # or nothing at all, and the collection itself comes back from a write.
        private def container_return(type : IR::Type, name : String, arity : Int32) : IR::Type?
          return string_return(name) if type.is_a?(IR::Type::StringTy)
          return unless type.is_a?(IR::Type::Nominal)
          case type.name
          when "Array" then array_return(type_element(type, 0), name)
          when "Hash"  then hash_return(type, name)
          end
        end

        private def array_return(element : IR::Type, name : String) : IR::Type?
          case name
          when "first", "last", "[]", "at", "slice", "pop", "shift", "min", "max"
            optional(element)
          when "fetch" then element
          when "join"  then IR::Type::StringTy.new
          when "to_a"  then IR::Type::Nominal.new("Array", [element]) unless element.is_a?(IR::Type::Top)
          end || sized(name)
        end

        # A hash answers from its key and value types: `h[:k]` is a value or
        # nothing, `keys` an array of keys, `values` an array of values.
        private def hash_return(type : IR::Type::Nominal, name : String) : IR::Type?
          case name
          when "[]", "fetch", "dig" then optional(hash_value(type))
          when "first", "min", "max", "min_by", "max_by", "find", "detect"
            optional(pair_type(type))
          when "values"                                  then parameterised("Array", hash_value(type))
          when "keys"                                    then parameterised("Array", hash_key(type))
          when "to_a", "entries", "sort", "sort_by"      then parameterised("Array", pair_type(type))
          when "key?", "has_key?", "include?", "member?" then IR::Type::BoolTy.new
          end || sized(name)
        end

        # `String` is a primitive type rather than a nominal one, so its
        # container methods are answered here.
        private def string_return(name : String) : IR::Type?
          case name
          when "[]", "slice", "at", "byteslice"           then optional(IR::Type::StringTy.new)
          when "chars"                                    then IR::Type::Nominal.new("Array", [IR::Type::StringTy.new])
          when "split"                                    then IR::Type::Nominal.new("Array", [IR::Type::StringTy.new])
          when "to_sym"                                   then IR::Type::SymbolTy.new
          when "to_s", "to_str", "dup", "clone", "freeze" then IR::Type::StringTy.new
          when "size", "length", "bytesize"               then IR::Type::IntTy.new
          when "empty?"                                   then IR::Type::BoolTy.new
          end
        end

        private def sized(name : String) : IR::Type?
          case name
          when "size", "length", "count" then IR::Type::IntTy.new
          when "empty?"                  then IR::Type::BoolTy.new
          end
        end

        private def optional(type : IR::Type) : IR::Type
          IR::Type::Union.new([type, IR::Type::NilTy.new]).normalize
        end

        private def type_element(type : IR::Type::Nominal, index : Int32) : IR::Type
          type.args[index]? || IR::Type::Top.new
        end

        # A union resolves only when every member has the same contract.
        private def union_return(type : IR::Type::Union, name : String, arity : Int32, record : Bool = false) : IR::Type?
          results = type.members.compact_map { |member| resolve_return(member, name, arity, record) }
          return if results.size != type.members.size
          rendered = results.map(&.to_lean)
          rendered.uniq!
          rendered.size == 1 ? results.first : nil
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
      end
    end
  end
end
