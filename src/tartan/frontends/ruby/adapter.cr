require "../syntax/unsupported"
require "../syntax/nodes"
require "../syntax/requires"
require "../syntax/frontend"

require "./serializer"

module Tartan
  module Frontends
    module Ruby
      # The only place that names prism's node shapes.
      #
      # `parse` turns a source file into the neutral `Syntax::Node` tree, so
      # everything after the parse is shared with the Crystal frontend. A
      # construct outside the supported subset becomes an `UnsupportedNode`
      # carrying a cutoff reason, which costs one method rather than the file.
      module Adapter
        extend self

        @@exception_parents = {} of String => String

        def parse(source : String, file : String) : Syntax::Node
          serializer = Serializer.new(source, Prism.serialize(source))
          errors = serializer.errors
          raise Syntax::ParseError.new(errors.first) unless errors.empty?
          tree = Converter.new(source, file).convert(serializer.root)
          @@exception_parents = collect_required_parents(serializer.root, file)
          tree
        rescue ex : Serializer::Error
          raise Syntax::ParseError.new(ex.message || "cannot decode the prism tree")
        end

        def exception_parents : Hash(String, String)
          @@exception_parents
        end

        # Collects exception superclasses from the files this file requires, so
        # a rescue can match a class declared elsewhere.  A file already seen is
        # skipped, which stops require cycles.
        private def collect_required_parents(root : Serializer::Node, file : String) : Hash(String, String)
          found = {} of String => String
          visited = Set(String).new
          visited.add(File.expand_path(file))
          collect_required_parents(root, file, found, visited)
          found
        end

        private def collect_required_parents(
          node : Serializer::Node,
          file : String,
          found : Hash(String, String),
          visited : Set(String),
        ) : Nil
          requires_in(node).each do |(required, relative)|
            dir = File.dirname(File.expand_path(file))
            path = Syntax::RequirePaths.resolve(required, dir, ".rb", relative)
            next unless path
            next if visited.includes?(path)
            visited.add(path)
            parsed = read_required(path)
            next unless parsed
            tree, root = parsed
            Syntax::Frontend.exception_parents(tree).each { |name, parent| found[name] ||= parent }
            collect_required_parents(root, path, found, visited)
          end
        end

        private def requires_in(node : Serializer::Node, found = [] of Tuple(String, Bool)) : Array(Tuple(String, Bool))
          if node.name == "CallNode" && node.node?("receiver").nil?
            name = node.string?("name")
            if name == "require" || name == "require_relative"
              arguments = node.node?("arguments").try(&.fetch_nodes("arguments")) || [] of Serializer::Node
              if arguments.size == 1 && arguments[0].name == "StringNode"
                if value = arguments[0].string?("unescaped")
                  found << {value, name == "require_relative"}
                end
              end
            end
          end
          node.fields.each_value do |field|
            case field
            when Serializer::Node
              requires_in(field, found)
            when Array(Serializer::Node?)
              field.each { |child| requires_in(child, found) if child }
            end
          end
          found
        end

        private def read_required(path : String) : Tuple(Syntax::Node, Serializer::Node)?
          source = File.read(path)
          serializer = Serializer.new(source, Prism.serialize(source))
          return if !serializer.errors.empty?
          {Converter.new(source, path).convert(serializer.root), serializer.root}
        rescue Serializer::Error | IO::Error
          nil
        end
      end

      # Prism node tree to the neutral tree.
      #
      # Prism reports byte offsets, so the converter keeps the line starts of
      # the source to turn a location into a `file:line:column` span.
      class Converter
        # `is_a?` targets that name a primitive type.
        PRIMITIVES = {
          "Integer"    => IR::Type::IntTy.new,
          "Float"      => IR::Type::FloatTy.new,
          "String"     => IR::Type::StringTy.new,
          "Symbol"     => IR::Type::SymbolTy.new,
          "NilClass"   => IR::Type::NilTy.new,
          "TrueClass"  => IR::Type::BoolTy.new,
          "FalseClass" => IR::Type::BoolTy.new,
        }

        def initialize(@source : String, @file : String)
          @line_starts = [0]
          @source.to_slice.each_with_index do |byte, index|
            @line_starts << index + 1 if byte === '\n'
          end
        end

        def convert(node : Serializer::Node) : Syntax::Node
          span = span_of(node)
          return convert_loop(node, span).as(Syntax::Node) if node.name.in?("WhileNode", "UntilNode")
          declaration(node, span) || statement(node, span) || expression(node, span) ||
            unsupported(Subset.reason(node.name), span)
        end

        # Nodes that introduce a scope or a method.
        private def declaration(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node?
          case node.name
          when "ProgramNode"             then convert(node.fetch_node("statements"))
          when "ModuleNode", "ClassNode" then convert_scope(node, span)
          when "SingletonClassNode"      then convert_singleton(node, span)
          when "DefNode"                 then convert_def(node, span)
          when "AliasMethodNode"         then convert_alias(node, span)
          when "AliasGlobalVariableNode" then convert_global_alias(node, span)
          end
        end

        # Nodes that bind or transfer control.
        private def statement(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node?
          case node.name
          when "StatementsNode"            then sequence(node, span)
          when "LocalVariableWriteNode"    then convert_assign(node, span)
          when "InstanceVariableWriteNode" then convert_ivar_write(node, span)
          when "GlobalVariableWriteNode"   then convert_global_write(node, span)
          when "ConstantWriteNode", "ConstantPathWriteNode"
            convert_constant_write(node, span)
          when "IfNode"            then convert_if(node, span)
          when "UnlessNode"        then convert_unless(node, span)
          when "AndNode", "OrNode" then convert_boolean(node, span)
          when "CaseNode"          then convert_case(node, span)
          when "BeginNode"         then convert_begin(node, span)
          when "ReturnNode"        then convert_return(node, span)
          end
        end

        # Value-producing nodes.
        private def expression(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node?
          case node.name
          when "CallNode"                 then convert_call(node, span)
          when "LocalVariableReadNode"    then Syntax::VarNode.new(node.string?("name") || "", span)
          when "InstanceVariableReadNode" then convert_ivar_read(node, span)
          when "GlobalVariableReadNode"   then convert_global_read(node, span)
          when "ConstantReadNode"         then Syntax::ConstantReadNode.new(node.string?("name") || "", span)
          when "ConstantPathNode"         then convert_constant_path(node, span)
          when "SelfNode"                 then Syntax::SelfNode.new(span)
          when "ParenthesesNode"          then convert(node.fetch_node("body"))
          when "LocalVariableOrWriteNode", "LocalVariableAndWriteNode",
               "LocalVariableOperatorWriteNode",
               "InstanceVariableOrWriteNode", "InstanceVariableAndWriteNode",
               "InstanceVariableOperatorWriteNode",
               "GlobalVariableOrWriteNode", "GlobalVariableAndWriteNode",
               "GlobalVariableOperatorWriteNode",
               "MultiWriteNode"
            convert_slot_write(node, span)
          else value(node, span)
          end
        end

        # Values a method can build or name directly.
        private def value(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node?
          case node.name
          when "ArrayNode"              then convert_collection(node, "Array", span)
          when "HashNode"               then convert_collection(node, "Hash", span)
          when "KeywordHashNode"        then convert_collection(node, "Hash", span)
          when "RangeNode"              then convert_collection(node, "Range", span)
          when "InterpolatedStringNode" then construct("String", IR::Type::StringTy.new, span)
          when "InterpolatedSymbolNode" then construct("Symbol", IR::Type::SymbolTy.new, span)
          when "RegularExpressionNode"  then construct("Regexp", IR::Type::Nominal.new("Regexp"), span)
          when "DefinedNode"            then convert_defined(span)
          when "IntegerNode", "FloatNode", "StringNode", "SymbolNode",
               "TrueNode", "FalseNode", "NilNode"
            literal(node, span)
          end
        end

        # `defined?(expr)` answers with the kind of thing the expression names,
        # as a string, or nil.  The argument is not evaluated at runtime, so it
        # is not translated either: a construct inside it cannot fail the method
        # because it never runs.
        private def convert_defined(span : IR::SourceSpan?) : Syntax::Node
          type = IR::Type::Union.new([IR::Type::StringTy.new, IR::Type::NilTy.new] of IR::Type).normalize
          construct("String", type, span)
        end

        # A literal list or hash.  The elements are kept so a body can be
        # translated: the type has no element type, but the parts still have to
        # be walked, because they may contain calls or unsupported nodes.
        #
        # shortcut: elements are typed but not stored, so `Array(Int)` and an
        # empty array look the same; add a parameterised type when a premise
        # needs to talk about element types.
        private def convert_collection(
          node : Serializer::Node,
          name : String,
          span : IR::SourceSpan?,
        ) : Syntax::Node
          parts = collection_parts(node)
          indexes = element_indexes(node, parts.size)
          keys = key_indexes(node, parts.size)
          construct(name, IR::Type::Nominal.new(name), span, parts, indexes, keys)
        end

        # A list has one element type for all its parts.  A hash is a flat list of
        # keys and values, so only the values describe the element type.
        private def element_indexes(node : Serializer::Node, size : Int32) : Array(Int32)
          return (0...size).to_a if node.name == "ArrayNode" || node.name == "RangeNode"
          return [] of Int32 unless node.name == "HashNode" || node.name == "KeywordHashNode"
          (0...size).select(&.odd?)
        end

        # The other half of the same list: which parts of a hash are its keys.
        private def key_indexes(node : Serializer::Node, size : Int32) : Array(Int32)
          return [] of Int32 unless node.name == "HashNode" || node.name == "KeywordHashNode"
          (0...size).select(&.even?)
        end

        private def collection_parts(node : Serializer::Node) : Array(Serializer::Node)
          case node.name
          when "ArrayNode"       then node.fetch_nodes("elements")
          when "HashNode"        then assoc_parts(node)
          when "KeywordHashNode" then assoc_parts(node)
          when "RangeNode"       then [node.node?("left"), node.node?("right")].compact
          else                        [] of Serializer::Node
          end
        end

        # A hash literal is a list of `key => value` pairs.
        private def assoc_parts(node : Serializer::Node) : Array(Serializer::Node)
          node.fetch_nodes("elements").flat_map do |pair|
            next [] of Serializer::Node unless pair.name == "AssocNode"
            [pair.node?("key"), pair.node?("value")].compact
          end
        end

        private def construct(
          name : String,
          type : IR::Type,
          span : IR::SourceSpan?,
          parts : Array(Serializer::Node) = [] of Serializer::Node,
          indexes : Array(Int32) = [] of Int32,
          keys : Array(Int32) = [] of Int32,
        ) : Syntax::Node
          Syntax::ConstructNode.new(name, parts.map { |part| convert(part) }, type, span, indexes, keys)
        end

        # `case x when ... else ... end`.  `when` is a `===` call, which the IR
        # does not model, so the adapter keeps the subject as the test and the
        # arms as branches.
        # Both loop forms may run the body zero or more times, so the value is
        # the body's type or nil either way.  `next`/`break` stay unsupported.
        private def convert_loop(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          condition = convert(node.fetch_node("predicate"))
          body = branch(node.node?("statements"), span)
          Syntax::LoopNode.new(condition, body, span)
        end

        # `left && right` and `left || right` yield one side or the other, so the
        # value is a branch whose sides are the two operands.  Nothing is
        # narrowed: the operands are not tests the IR can model.
        private def convert_boolean(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          left = convert(node.fetch_node("left"))
          right = convert(node.fetch_node("right"))
          return Syntax::IfNode.new(left, right, left, span) if node.name == "AndNode"
          Syntax::IfNode.new(left, left, right, span)
        end

        private def convert_case(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          subject = node.node?("predicate").try { |child| convert(child) }
          arms = node.fetch_nodes("conditions").map { |arm| convert_when(arm) }
          else_node = node.node?("else_clause").try { |child| branch(child.node?("statements"), span) }
          Syntax::CaseNode.new(subject, arms, else_node, span)
        end

        private def convert_when(node : Serializer::Node) : Syntax::WhenNode
          conditions = node.fetch_nodes("conditions").map { |condition| convert(condition) }
          Syntax::WhenNode.new(conditions, branch(node.node?("statements"), span_of(node)), span_of(node))
        end

        # `begin`/`rescue`.  `ensure` and `else` do not change the value, so they
        # are evaluated for their own translation and the result is the union of
        # the body and the rescue.
        private def convert_begin(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          body = branch(node.node?("statements"), span)
          rescue_clause = node.node?("rescue_clause")
          return body unless rescue_clause
          convert_rescue(body, rescue_clause, span)
        end

        # A rescue clause may carry another one for the exceptions its own does
        # not handle, so the handlers chain.
        private def convert_rescue(
          body : Syntax::Node,
          clause : Serializer::Node,
          span : IR::SourceSpan?,
          chained : Bool = false,
        ) : Syntax::Node
          rescue_body = branch(clause.node?("statements"), span)
          subsequent = clause.node?("subsequent")
          rescue_body = convert_rescue(rescue_body, subsequent, span, true) if subsequent
          variable = clause.node?("reference").try(&.string?("name"))
          caught = clause.fetch_nodes("exceptions").compact_map { |node| path_name(node) }
          Syntax::RescueNode.new(body, rescue_body, variable, span, caught, chained)
        end

        private def literal(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node?
          case node.name
          when "IntegerNode" then integer_literal(node, span)
          when "FloatNode"   then Syntax::LitNode.new(node.float?("value"), span)
          when "StringNode"  then Syntax::LitNode.new(node.string?("unescaped"), span)
          when "SymbolNode"  then symbol(node, span)
          when "TrueNode"    then Syntax::LitNode.new(true, span)
          when "FalseNode"   then Syntax::LitNode.new(false, span)
          when "NilNode"     then Syntax::LitNode.new(nil, span)
          end
        end

        private def integer_literal(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          value = node.fields["value"]?
          case value
          when Int32, Int64 then Syntax::LitNode.new(value.to_i64, span)
          when BigInt
            unsupported("an integer literal outside Int64 is not modelled", span)
          else
            unsupported("an integer literal without a value is not modelled", span)
          end
        end

        private def symbol(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          Syntax::LitNode.new(IR::SymbolLiteral.new(node.string?("unescaped") || ""), span)
        end

        # `x ||= v` and `x &&= v` differ only in whether the right side runs, so
        # both keep the old value or the new one.  `x += v` is `x = x + v`, so its
        # operator is a call on whatever the slot held.  One node covers all
        # three, since they differ only in the slot and in that operator.
        private def convert_slot_write(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          return convert_multi_write(node, span) if node.name == "MultiWriteNode"
          operator = op_assign_operator(node)
          return unsupported("an assignment without an operator", span) if operator == ""
          Syntax::OpAssignNode.new(
            node.string?("name") || "",
            op_assign_target(node),
            convert(node.fetch_node("value")),
            operator,
            op_assign_kind(node),
            span,
          )
        end

        private def op_assign_target(node : Serializer::Node) : Syntax::OpAssignNode::Target
          return Syntax::OpAssignNode::Target::Ivar if node.name.starts_with?("InstanceVariable")
          return Syntax::OpAssignNode::Target::Global if node.name.starts_with?("GlobalVariable")
          Syntax::OpAssignNode::Target::Local
        end

        # An operator form carries the operator it applies; `||=` and `&&=` have
        # none, and an operator form without one is a bug rather than a union.
        private def op_assign_operator(node : Serializer::Node) : String?
          return unless node.name.ends_with?("OperatorWriteNode")
          node.string?("binary_operator") || ""
        end

        private def op_assign_kind(node : Serializer::Node) : Syntax::OpAssignNode::Kind
          return Syntax::OpAssignNode::Kind::Or if node.name.includes?("OrWriteNode")
          return Syntax::OpAssignNode::Kind::And if node.name.includes?("AndWriteNode")
          Syntax::OpAssignNode::Kind::Operator
        end

        # `a, b = 1, 2`.  Only plain names are targets: a splat, a nested group or
        # an attribute write on the left is a different construct, not another
        # name for the same value.
        private def convert_multi_write(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          targets = node.fetch_nodes("lefts")
          names = targets.map(&.string?("name"))
          plain = node.node?("rest").nil? && !targets.empty? && names.all?(&.itself)
          return unsupported("a multiple assignment with more than plain names", span) unless plain
          Syntax::MultiAssignNode.new(names.compact, convert(node.fetch_node("value")), span)
        end

        private def convert_assign(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          Syntax::AssignNode.new(
            node.string?("name") || "",
            convert(node.fetch_node("value")),
            span,
          )
        end

        private def sequence(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          nodes = node.fetch_nodes("body").map { |child| convert(child) }
          return Syntax::NopNode.new(span) if nodes.empty?
          nodes.size == 1 ? nodes.first : Syntax::SeqNode.new(nodes, span)
        end

        private def convert_scope(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          name = node.string?("name") || path_name(node.fetch_node("constant_path")) || ""
          body = node.node?("body").try { |child| convert(child) }
          if node.name == "ModuleNode"
            Syntax::ModuleNode.new(name, body, span)
          else
            superclass = node.node?("superclass").try { |parent| path_name(parent) }
            Syntax::ClassNode.new(name, body, span, superclass)
          end
        end

        # `Outer::Inner` for a nested constant path, or nil when a part of the
        # path is something other than a constant (`foo::Bar`), so the caller can
        # say what it could not read instead of inventing a name.
        private def path_name(node : Serializer::Node) : String?
          return node.string?("name") || "" if node.name == "ConstantReadNode"
          return unless node.name == "ConstantPathNode"
          own = node.string?("name") || ""
          parent = node.node?("parent")
          return own unless parent
          outer = path_name(parent)
          return unless outer
          "#{outer}::#{own}"
        end

        private def convert_constant_path(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          path = path_name(node)
          return unsupported("a constant path that is not all constants", span) unless path
          Syntax::ConstantPathNode.new(path, span)
        end

        # `class << self` is the class method body of the enclosing class, so
        # its definitions are spliced into the class body as class methods.
        # `class << object` names some other object and stays unsupported.
        private def convert_singleton(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          expression = node.node?("expression")
          return unsupported("`class << object` is not modelled", span) unless expression.try(&.name) == "SelfNode"
          body = node.node?("body") || return Syntax::NopNode.new(span)
          statements = body.name == "StatementsNode" ? body.fetch_nodes("body") : [body]
          nodes = statements.map { |child| convert_class_member(child) }
          return Syntax::NopNode.new(span) if nodes.empty?
          nodes.size == 1 ? nodes.first : Syntax::SeqNode.new(nodes, span)
        end

        # Inside `class << self` a `def` is a class method; anything else is
        # converted as usual.
        private def convert_class_member(node : Serializer::Node) : Syntax::Node
          span = span_of(node)
          return convert_def(node, span, class_method: true) if node.name == "DefNode"
          return convert_alias(node, span, class_method: true) if node.name == "AliasMethodNode"
          convert(node)
        end

        # `alias new old`.  The two names refer to one body, so the alias records
        # the indirection and carries no code: the target is the method that gets
        # proved.  `alias $new $old` is a different node with the same shape.
        private def convert_alias(node : Serializer::Node, span : IR::SourceSpan?, class_method : Bool = false) : Syntax::Node
          name = symbol_name(node.node?("new_name"))
          target = symbol_name(node.node?("old_name"))
          return unsupported(Subset.reason("AliasMethodNode"), span) unless name && target
          Syntax::AliasNode.new(name, target, span, class_method)
        end

        # A method name in an `alias`.  An operator alias (`alias == eql?`) is a
        # symbol node like any other name.
        private def symbol_name(node : Serializer::Node?) : String?
          return unless node
          return unless node.name == "SymbolNode"
          node.string?("unescaped")
        end

        private def convert_def(node : Serializer::Node, span : IR::SourceSpan?, class_method : Bool = false) : Syntax::Node
          receiver = node.node?("receiver")
          problem = parameter_problem(node.node?("parameters"), span)
          params = params_of(node.node?("parameters"))
          body = node.node?("body").try { |child| convert(child) }
          Syntax::DefNode.new(
            node.string?("name") || "",
            params,
            nil,
            body,
            span,
            problem,
            class_method || receiver.try(&.name) == "SelfNode",
          )
        end

        # A destructuring parameter binds names to parts of one argument, which
        # the IR does not model.  The remaining kinds have a fixed type: `*rest`
        # is an `Array`, `**keywords` a `Hash` and `&block` a `Proc`, so they are
        # bound to the nominal type instead of costing the method.
        private def parameter_problem(node : Serializer::Node?, span : IR::SourceSpan?) : Syntax::UnsupportedNode?
          return if node.nil?
          return destructuring_parameters(span) if destructuring?(node)
          nil
        end

        # The nominal type a rest, keyword-rest or block parameter has inside
        # the body.  A missing name is not a parameter the body can read.
        private def kinds_of(node : Serializer::Node?) : Array(Tuple(String, IR::Type))
          return [] of Tuple(String, IR::Type) unless node
          facts = [] of Tuple(String, IR::Type)
          rest = node.node?("rest")
          if rest
            name = rest.string?("name")
            facts << {name, IR::Type::Nominal.new("Array")} if name
          end
          keyword_rest = node.node?("keyword_rest")
          if keyword_rest
            name = keyword_rest.name == "BlockParameterNode" ? nil : keyword_rest.string?("name")
            facts << {name, IR::Type::Nominal.new("Hash")} if name
          end
          block = node.node?("block")
          if block
            name = block.string?("name")
            facts << {name, IR::Type::Nominal.new("Proc")} if name
          end
          facts
        end

        # A destructuring parameter has no name of its own: `def f((a, b))`
        # binds `a` and `b` to parts of one argument, which the IR does not
        # model.  Binding it as an unnamed parameter loses the names the body
        # reads, so the method is a cutoff instead.
        private def destructuring?(node : Serializer::Node) : Bool
          %w[requireds optionals posts keywords].any? do |field|
            node.fetch_nodes(field).any? { |param| param.string?("name").nil? }
          end
        end

        private def destructuring_parameters(span : IR::SourceSpan?) : Syntax::UnsupportedNode
          Syntax::UnsupportedNode.new(
            IR::CutoffReason::UnsupportedSyntax,
            "destructuring parameters are not supported",
            span,
          )
        end

        # Parameters in source order: requireds, optionals, posts, keywords, then
        # the rest, keyword-rest and block parameters, which have a fixed type.
        private def params_of(node : Serializer::Node?) : Array(Syntax::ParamNode)
          return [] of Syntax::ParamNode unless node
          positional = %w[requireds optionals posts keywords].flat_map do |field|
            kind = field == "keywords" ? :keyword : :required
            node.fetch_nodes(field).map do |param|
              default = param.node?("value").try { |child| convert(child) }
              Syntax::ParamNode.new(param.string?("name") || "", nil, span_of(param), default, kind)
            end
          end
          kinds_of(node).reduce(positional) do |params, (name, type)|
            params + [Syntax::ParamNode.new(name, type, span_of(node))]
          end
        end

        # `MAX = 10` names the constant itself; `Config::MAX = 10` names it by a
        # path, which the file-level table keys by the whole name.  `cxx::LANGUAGE
        # = v` on a local is a method call, not a constant assignment, and stays
        # a cutoff rather than becoming a constant named by nothing.
        private def convert_constant_write(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          name = node.string?("name") || path_name(node.fetch_node("target"))
          return unsupported("a constant assignment to something other than a constant", span) unless name
          Syntax::ConstantWriteNode.new(name, convert(node.fetch_node("value")), span)
        end

        private def convert_ivar_read(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          Syntax::IvarReadNode.new(node.string?("name") || "", span)
        end

        private def convert_global_read(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          Syntax::GlobalReadNode.new(node.string?("name") || "", span)
        end

        private def convert_global_write(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          Syntax::GlobalWriteNode.new(
            node.string?("name") || "",
            convert(node.fetch_node("value")),
            span,
          )
        end

        private def convert_global_alias(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          name = global_name_of(node.node?("new_name"))
          target = global_name_of(node.node?("old_name"))
          return unsupported("a global alias with two literal names", span) unless name && target
          Syntax::AliasNode.new(name, target, span, global: true)
        end

        # A global name in `alias $new $old`.  Both sides are reads, not symbol
        # nodes: the alias renames a variable, not a method.  A symbol node has no
        # `name` field, so a method alias cannot slip through here; `$!` and `$~`
        # are back-reference reads that address a global slot like any other,
        # which is all the alias needs to know about them.
        private def global_name_of(node : Serializer::Node?) : String?
          node.try(&.string?("name"))
        end

        private def convert_ivar_write(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          Syntax::IvarWriteNode.new(
            node.string?("name") || "",
            convert(node.fetch_node("value")),
            span,
          )
        end

        private def convert_call(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          name = node.string?("name") || ""
          arguments = node.node?("arguments").try(&.fetch_nodes("arguments")) || [] of Serializer::Node
          receiver = node.node?("receiver")
          test = convert_test(name, receiver, arguments, span)
          return test if test
          Syntax::CallNode.new(
            receiver.try { |child| convert(child) },
            name,
            arguments.map { |argument| convert(argument) },
            convert_block(node.node?("block"), span),
            span,
          )
        end

        # A block is translated, not skipped: its parameter types come from the
        # receiver, so `[1, 2].each { |x| x + 1 }` knows `x` is an `Int`.
        private def convert_block(node : Serializer::Node?, span : IR::SourceSpan?) : Syntax::BlockNode?
          return unless node
          params = block_params(node.node?("parameters"))
          return unless params
          Syntax::BlockNode.new(params, branch(node.node?("body"), span), span)
        end

        # `|x|`, `|x, i|`, `_1`, `it`, or no parameters at all.  A destructured
        # or splatted block parameter binds names to parts of one value, which
        # the IR does not model, so the block stays a cutoff.
        private def block_params(node : Serializer::Node?) : Array(String)?
          return [] of String unless node
          # `|x|` arrives wrapped: the block parameters carry shadowed locals
          # next to the parameter list the body reads.
          if node.name == "BlockParametersNode"
            inner = node.node?("parameters")
            return [] of String unless inner
            return block_params(inner)
          end
          return numbered_params(node) if node.name == "NumberedParametersNode"
          return ["it"] of String if node.name == "ItParametersNode"
          names = node.fetch_nodes("requireds").map(&.string?("name"))
          return if names.any?(Nil)
          return unless node.fetch_nodes("optionals").empty? && node.fetch_nodes("rest").empty?
          return unless node.node?("keyword_rest").nil? && node.node?("block").nil?
          names.compact
        end

        private def numbered_params(node : Serializer::Node) : Array(String)?
          count = node.int?("maximum")
          return unless count
          return ["_1"] if count < 1
          (1..count).map { |index| "_#{index}" }
        end

        # `x.is_a?(String)` and `x.nil?` are the two runtime tests the IR
        # models; every other call is a plain call.
        private def convert_test(
          name : String,
          receiver : Serializer::Node?,
          arguments : Array(Serializer::Node),
          span : IR::SourceSpan?,
        ) : Syntax::Node?
          return unless receiver
          if name == "nil?" && arguments.empty?
            return Syntax::IsANode.new(convert(receiver), IR::Type::NilTy.new, true, span)
          end
          return unless name == "is_a?" && arguments.size == 1
          type = test_type(arguments.first)
          return unless type
          Syntax::IsANode.new(convert(receiver), type, false, span)
        end

        private def test_type(node : Serializer::Node) : IR::Type?
          return unless node.name == "ConstantReadNode"
          name = node.string?("name")
          return unless name
          PRIMITIVES[name]? || IR::Type::Nominal.new(name)
        end

        private def convert_if(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          then_node = branch(node.node?("statements"), span)
          subsequent = node.node?("subsequent")
          else_node = convert_subsequent(subsequent, span)
          Syntax::IfNode.new(convert(node.fetch_node("predicate")), then_node, else_node, span)
        end

        private def convert_subsequent(subsequent : Serializer::Node?, span : IR::SourceSpan?) : Syntax::Node?
          return unless subsequent
          case subsequent.name
          when "ElseNode" then branch(subsequent.node?("statements"), span)
          when "IfNode"   then convert(subsequent)
          end
        end

        private def convert_unless(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          Syntax::IfNode.new(
            convert(node.fetch_node("predicate")),
            branch(node.node?("else_clause").try(&.node?("statements")), span),
            branch(node.node?("statements"), span),
            span,
          )
        end

        private def branch(node : Serializer::Node?, span : IR::SourceSpan?) : Syntax::Node
          node ? convert(node) : Syntax::NopNode.new(span)
        end

        private def convert_return(node : Serializer::Node, span : IR::SourceSpan?) : Syntax::Node
          value = node.node?("arguments").try(&.fetch_nodes("arguments").first?)
          Syntax::ReturnNode.new(value ? convert(value) : Syntax::NopNode.new(span), span)
        end

        private def unsupported(detail : String, span : IR::SourceSpan?) : Syntax::Node
          Syntax::UnsupportedNode.new(IR::CutoffReason::UnsupportedSyntax, detail, span)
        end

        private def span_of(node : Serializer::Node) : IR::SourceSpan?
          location = node.location
          return if location.length.zero?
          start_line, start_column = position(location.start)
          end_line, end_column = position(location.stop)
          IR::SourceSpan.new(@file, start_line, start_column, end_line, end_column)
        end

        # Byte offset to one-based line and column.
        private def position(offset : Int32) : Tuple(Int32, Int32)
          index = @line_starts.bsearch_index { |start| start > offset }
          line = index ? index : @line_starts.size
          line_start = @line_starts[line - 1]
          {line, offset - line_start + 1}
        end
      end
    end
  end
end
