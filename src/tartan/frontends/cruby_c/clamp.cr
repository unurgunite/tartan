require "json"
require "../../ir"

module Tartan
  module Frontends
    module CrubyC
      # A literal rendered at the selected integer width, using the same
      # spelling in clamp conditions, path preconditions and witnesses.
      module ClampText
        extend self

        def literal(value : Int64, type : String) : String
          max = type == "Int64" ? Int64::MAX : Int32::MAX.to_i64
          min = type == "Int64" ? Int64::MIN : Int32::MIN.to_i64
          if value == max
            "#{type}.maxValue"
          elsif value == min
            "#{type}.minValue"
          else
            "(#{value} : #{type})"
          end
        end
      end

      # An integer expression as the clamp recognition sees it: a named local,
      # an integer literal, a negation, a comparison or a logical operator over
      # further expressions.  Any other node does not parse, so a clamp the
      # subset cannot read is not recognised rather than approximated.
      class ClampExpr
        enum Op
          Var
          Lit
          Add
          Sub
          Lt
          Le
          Gt
          Ge
          Eq
          Ne
          And
          Or
          Not
          Neg
        end

        getter op : Op
        getter name : String
        getter left : ClampExpr?
        getter right : ClampExpr?
        getter literal : Int64

        def initialize(@op : Op, @name : String = "", @left : ClampExpr? = nil, @right : ClampExpr? = nil, @literal : Int64 = 0_i64)
        end

        def var : ClampExpr?
          @op == Op::Var ? self : nil
        end

        def lit : Int64?
          @op == Op::Lit ? @literal : nil
        end

        def to_lean(type : String = "Int64") : String
          case @op
          when Op::Var
            @name
          when Op::Lit
            ClampText.literal(@literal, type)
          when Op::Neg
            "-#{operand(@left, type)}"
          when Op::Not
            "¬ (#{operand(@left, type)})"
          else
            mark = symbol || return ""
            "(#{operand(@left, type)} #{mark} #{operand(@right, type)})"
          end
        end

        private def symbol : String?
          case @op
          when Op::Add then "+"
          when Op::Sub then "-"
          when Op::Lt  then "<"
          when Op::Le  then "≤"
          when Op::Gt  then ">"
          when Op::Ge  then "≥"
          when Op::Eq  then "="
          when Op::Ne  then "≠"
          when Op::And then "∧"
          when Op::Or  then "∨"
          end
        end

        private def operand(expr : ClampExpr?, type : String) : String
          expr ? expr.to_lean(type) : "0"
        end
      end

      # One side of a path comparison: a local name or an integer constant.
      struct PathOperand
        getter name : String?
        getter value : Int64?

        def initialize(@name : String?, @value : Int64?)
        end

        def self.variable(name : String) : PathOperand
          new(name, nil)
        end

        def self.literal(value : Int64) : PathOperand
          new(nil, value)
        end

        def ==(other : PathOperand) : Bool
          @name == other.name && @value == other.value
        end
      end

      # A comparison an enclosing if/else asserts on the path reaching a clamp:
      # `left op right` in C's signed arithmetic.  Negating flips the relation.
      struct PathCondition
        enum Op
          Lt
          Le
          Gt
          Ge
          Eq
          Ne
        end

        getter left : PathOperand
        getter op : Op
        getter right : PathOperand

        def initialize(@left : PathOperand, @op : Op, @right : PathOperand)
        end

        def ==(other : PathCondition) : Bool
          @left == other.left && @op == other.op && @right == other.right
        end

        def negate : PathCondition
          op = case @op
               when Op::Lt then Op::Ge
               when Op::Le then Op::Gt
               when Op::Gt then Op::Le
               when Op::Ge then Op::Lt
               when Op::Eq then Op::Ne
               else             Op::Eq
               end
          PathCondition.new(@left, op, @right)
        end

        def variables : Array(String)
          names = [] of String
          if name = @left.name
            names << name
          end
          if name = @right.name
            names << name
          end
          names
        end

        def holds?(values : Hash(String, Int64)) : Bool
          left = operand_value(@left, values) || return false
          right = operand_value(@right, values) || return false
          case @op
          when Op::Lt then left < right
          when Op::Le then left <= right
          when Op::Gt then left > right
          when Op::Ge then left >= right
          when Op::Eq then left == right
          else             left != right
          end
        end

        def to_lean(type : String = "Int64") : String
          "#{operand_lean(@left, type)} #{symbol} #{operand_lean(@right, type)}"
        end

        def to_lean_at(values : Hash(String, Int64), type : String = "Int64") : String
          "#{operand_lean_at(@left, values, type)} #{symbol} #{operand_lean_at(@right, values, type)}"
        end

        private def operand_value(operand : PathOperand, values : Hash(String, Int64)) : Int64?
          if name = operand.name
            values[name]?
          else
            operand.value
          end
        end

        private def operand_lean(operand : PathOperand, type : String) : String
          if name = operand.name
            name
          else
            ClampText.literal(operand.value || 0_i64, type)
          end
        end

        private def operand_lean_at(operand : PathOperand, values : Hash(String, Int64), type : String) : String
          if name = operand.name
            ClampText.literal(values[name]? || 0_i64, type)
          else
            ClampText.literal(operand.value || 0_i64, type)
          end
        end

        private def symbol : String
          case @op
          when Op::Lt then "<"
          when Op::Le then "≤"
          when Op::Gt then ">"
          when Op::Ge then "≥"
          when Op::Eq then "="
          else             "≠"
          end
        end
      end

      # A length clamp recognised in a C body: `if (cond) { len = a - b; }`
      # with no else branch.  `Additive` checks `orig < pos + len`, whose sum
      # can wrap in 64-bit signed arithmetic; `Subtractive` checks
      # `len > orig - pos`, which cannot.  `preconditions` are the comparisons
      # an enclosing if/else asserts on the path to the clamp.
      struct Clamp
        enum Shape
          Additive
          Subtractive
        end

        getter function : String
        getter shape : Shape
        getter orig : String
        getter pos : String
        getter len : String
        getter span : IR::SourceSpan
        getter preconditions : Array(PathCondition)
        getter condition_expr : ClampExpr?

        def initialize(
          @function : String,
          @shape : Shape,
          @orig : String,
          @pos : String,
          @len : String,
          @span : IR::SourceSpan,
          @preconditions : Array(PathCondition) = [] of PathCondition,
          @condition_expr : ClampExpr? = nil,
        )
        end

        # The condition as a Lean expression over `type`.
        def lean_condition(type : String = "Int64") : String
          if expr = @condition_expr
            expr.to_lean(type)
          else
            case @shape
            when Shape::Additive then "#{@orig} < #{@pos} + #{@len}"
            else                      "#{@len} > #{@orig} - #{@pos}"
            end
          end
        end

        def condition : String
          lean_condition
        end

        # The value the branch stores, as a Lean expression.
        def stored : String
          "#{@orig} - #{@pos}"
        end
      end

      # An if statement whose then-branch stores `len = a - b` into an integer
      # local but whose condition does not match either clamp shape.  It is kept
      # so c-verify can report it as a cutoff with a reason instead of leaving
      # it silently unproven.
      struct UnrecognisedClamp
        getter function : String
        getter span : IR::SourceSpan
        getter reason : String

        def initialize(@function : String, @span : IR::SourceSpan, @reason : String)
        end
      end

      # Finds the clamps in one function body.  The walk is separate from the
      # guard walk in the parser: a clamp lives on its own, and reading the
      # statement directly keeps the guard state free of value tracking.
      module ClampScan
        extend self

        NORETURN_CALLS = {"rb_raise", "rb_bug", "rb_fatal", "rb_exc_raise"}

        # Variables a statement may write; `all` marks an indirect write or a
        # pointer argument that can alias any tracked local.
        private class WriteSet
          getter names : Array(String)
          getter? all : Bool

          def initialize
            @names = [] of String
            @all = false
          end

          def add(name : String) : Nil
            @names << name unless @names.includes?(name)
          end

          def add_all
            @all = true
          end
        end

        def in_function(node : JSON::Any, function : String, path : String) : Array(Clamp)
          scan_all(node, function, path).clamps
        end

        # Scans one function once and returns both the recognised clamps and the
        # clamp-shaped statements whose shape or condition is outside the subset.
        def scan_all(node : JSON::Any, function : String, path : String) : {clamps: Array(Clamp), unrecognised: Array(UnrecognisedClamp)}
          found = [] of Clamp
          unrecognised = [] of UnrecognisedClamp
          walk(node, function, path, [] of PathCondition, found, unrecognised)
          {clamps: found, unrecognised: unrecognised}
        end

        # Walks statements in execution order, carrying the comparisons that
        # dominate the current point.  An if adds its condition in the branch it
        # selects and the negation in the other; a terminating branch makes its
        # negation hold after the if.  Writes invalidate conditions on the
        # variables they touch, and a label drops everything because a goto can
        # enter it from outside.
        private def walk(
          node : JSON::Any,
          function : String,
          path : String,
          pre : Array(PathCondition),
          found : Array(Clamp),
          unrecognised : Array(UnrecognisedClamp),
        ) : Array(PathCondition)
          object = node.as_h? || return pre
          case object["kind"]?.try(&.as_s?)
          when "FunctionDecl"            then walk_function(object, function, path, pre, found, unrecognised)
          when "CompoundStmt"            then walk_children(object, function, path, pre, found, unrecognised)
          when "CaseStmt", "DefaultStmt" then walk_case(object, function, path, found, unrecognised)
          when "IfStmt"                  then walk_if(object, function, path, pre, found, unrecognised)
          when "LabelStmt"               then walk_label(object, function, path, found, unrecognised)
          when "WhileStmt", "ForStmt", "DoStmt", "SwitchStmt"
            walk_loop(node, object, function, path, pre, found, unrecognised)
          else
            walk_other(node, object, function, path, pre, found, unrecognised)
          end
        end

        private def walk_other(
          node : JSON::Any,
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          pre : Array(PathCondition),
          found : Array(Clamp),
          unrecognised : Array(UnrecognisedClamp),
        ) : Array(PathCondition)
          current = walk_children(object, function, path, pre, found, unrecognised)
          writes = WriteSet.new
          collect_writes(node, writes)
          invalidate(current, writes)
        end

        private def children(object : Hash(String, JSON::Any)) : Array(JSON::Any)
          object["inner"]?.try(&.as_a?) || [] of JSON::Any
        end

        private def walk_function(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          pre : Array(PathCondition),
          found : Array(Clamp),
          unrecognised : Array(UnrecognisedClamp),
        ) : Array(PathCondition)
          children(object).each do |child|
            if child.as_h?.try(&.["kind"]?.try(&.as_s?)) == "CompoundStmt"
              walk(child, function, path, pre, found, unrecognised)
            end
          end
          pre
        end

        private def walk_children(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          pre : Array(PathCondition),
          found : Array(Clamp),
          unrecognised : Array(UnrecognisedClamp),
        ) : Array(PathCondition)
          current = pre
          children(object).each { |child| current = walk(child, function, path, current, found, unrecognised) }
          current
        end

        private def walk_label(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          found : Array(Clamp),
          unrecognised : Array(UnrecognisedClamp),
        ) : Array(PathCondition)
          cleared = [] of PathCondition
          children(object).each { |child| walk(child, function, path, cleared, found, unrecognised) }
          cleared
        end

        # A case label can be entered directly, so facts from an earlier case
        # body do not dominate it.
        private def walk_case(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          found : Array(Clamp),
          unrecognised : Array(UnrecognisedClamp),
        ) : Array(PathCondition)
          cleared = [] of PathCondition
          children(object).each { |child| walk(child, function, path, cleared, found, unrecognised) }
          cleared
        end

        private def walk_loop(
          node : JSON::Any,
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          pre : Array(PathCondition),
          found : Array(Clamp),
          unrecognised : Array(UnrecognisedClamp),
        ) : Array(PathCondition)
          writes = WriteSet.new
          collect_writes(node, writes)
          base = invalidate(pre, writes)
          children(object).each { |child| walk(child, function, path, base, found, unrecognised) }
          base
        end

        private def walk_if(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          pre : Array(PathCondition),
          found : Array(Clamp),
          unrecognised : Array(UnrecognisedClamp),
        ) : Array(PathCondition)
          parts = children(object)
          return pre if parts.size < 2
          condition_node = parts[0]
          then_node = parts[1]
          else_node = parts[2]?
          writes = WriteSet.new
          collect_writes(condition_node, writes)
          base = invalidate(pre, writes)
          record_if(object, function, path, base, found, unrecognised)
          then_facts, else_facts = facts_for(condition_node)
          then_out = walk(then_node, function, path, base + then_facts, found, unrecognised)
          else_out = else_node ? walk(else_node, function, path, base + else_facts, found, unrecognised) : base + else_facts
          merge_branches(then_out, else_out, then_node, else_node)
        end

        private def facts_for(condition_node : JSON::Any) : {Array(PathCondition), Array(PathCondition)}
          then_facts = [] of PathCondition
          else_facts = [] of PathCondition
          if condition = expr(condition_node)
            facts_from_expr(condition, true, then_facts)
            facts_from_expr(condition, false, else_facts)
          end
          {then_facts, else_facts}
        end

        private def merge_branches(
          then_out : Array(PathCondition),
          else_out : Array(PathCondition),
          then_node : JSON::Any,
          else_node : JSON::Any?,
        ) : Array(PathCondition)
          then_term = terminates?(then_node)
          else_term = else_node ? terminates?(else_node) : false
          return [] of PathCondition if then_term && else_term
          return else_out if then_term
          return then_out if else_term
          then_out.select { |fact| else_out.includes?(fact) }
        end

        # Collects the facts a condition implies when `positive` is true, or
        # the facts its negation implies when false.  A conjunction gives both
        # sides; a disjunction only gives both sides when negated.
        private def facts_from_expr(expr : ClampExpr, positive : Bool, facts : Array(PathCondition)) : Nil
          case expr.op
          when ClampExpr::Op::And
            return unless positive
            recurse_facts(expr, true, facts)
          when ClampExpr::Op::Or
            return if positive
            recurse_facts(expr, false, facts)
          when ClampExpr::Op::Not
            expr.left.try { |left| facts_from_expr(left, !positive, facts) }
          else
            if condition = comparison_fact(expr, positive)
              facts << condition
            end
          end
        end

        private def recurse_facts(expr : ClampExpr, positive : Bool, facts : Array(PathCondition)) : Nil
          expr.left.try { |left| facts_from_expr(left, positive, facts) }
          expr.right.try { |right| facts_from_expr(right, positive, facts) }
        end

        private def comparison_fact(expr : ClampExpr, positive : Bool) : PathCondition?
          op = comparison_op(expr.op) || return
          left = operand_for(expr.left) || return
          right = operand_for(expr.right) || return
          condition = PathCondition.new(left, op, right)
          positive ? condition : condition.negate
        end

        private def comparison_op(op : ClampExpr::Op) : PathCondition::Op?
          case op
          when ClampExpr::Op::Lt then PathCondition::Op::Lt
          when ClampExpr::Op::Le then PathCondition::Op::Le
          when ClampExpr::Op::Gt then PathCondition::Op::Gt
          when ClampExpr::Op::Ge then PathCondition::Op::Ge
          when ClampExpr::Op::Eq then PathCondition::Op::Eq
          when ClampExpr::Op::Ne then PathCondition::Op::Ne
          end
        end

        private def operand_for(expr : ClampExpr?) : PathOperand?
          value = expr || return
          if var = value.var
            return PathOperand.variable(var.name)
          end
          if lit = value.lit
            return PathOperand.literal(lit)
          end
          if value.op == ClampExpr::Op::Neg
            if inner = value.left
              if lit = inner.lit
                return PathOperand.literal(-lit)
              end
            end
          end
          nil
        end

        private def relevant_preconditions(pre : Array(PathCondition), orig : String, pos : String, len : String) : Array(PathCondition)
          names = Set{orig, pos, len}
          seen = Set(String).new
          result = [] of PathCondition
          pre.each do |condition|
            next unless condition.variables.all? { |name| names.includes?(name) }
            next unless seen.add?(condition.to_lean)
            result << condition
          end
          result
        end

        private def invalidate(pre : Array(PathCondition), writes : WriteSet) : Array(PathCondition)
          return [] of PathCondition if writes.all?
          return pre if writes.names.empty?
          pre.reject { |condition| condition.variables.any? { |name| writes.names.includes?(name) } }
        end

        # Records assignments, declarations, address-taken locals and calls
        # with pointer arguments, which may write through an alias.
        private def collect_writes(node : JSON::Any, writes : WriteSet) : Nil
          object = node.as_h? || return
          kind = object["kind"]?.try(&.as_s?)
          opcode = object["opcode"]?.try(&.as_s?)
          parts = children(object)
          case kind
          when "BinaryOperator", "CompoundAssignOperator"
            collect_binary_write(kind, opcode, parts.first?, writes)
          when "UnaryOperator"
            collect_unary_write(opcode, parts.first?, writes)
          when "VarDecl"
            if name = object["name"]?.try(&.as_s?)
              writes.add(name)
            end
          when "CallExpr"
            collect_call_writes(parts, writes)
          end
          parts.each { |child| collect_writes(child, writes) }
        end

        private def collect_binary_write(kind : String?, opcode : String?, child : JSON::Any?, writes : WriteSet) : Nil
          return unless kind == "CompoundAssignOperator" || opcode == "="
          record_write(child, writes)
        end

        private def collect_unary_write(opcode : String?, child : JSON::Any?, writes : WriteSet) : Nil
          return unless opcode && opcode.in?({"++", "--", "&"})
          record_write(child, writes)
        end

        private def record_write(child : JSON::Any?, writes : WriteSet) : Nil
          if target = plain_variable(child)
            writes.add(target)
          else
            writes.add_all
          end
        end

        private def collect_call_writes(parts : Array(JSON::Any), writes : WriteSet) : Nil
          parts.each_with_index do |child, index|
            next if index == 0
            if target = address_of_plain_variable(child)
              writes.add(target)
            elsif pointer_argument?(child)
              writes.add_all
            end
          end
        end

        private def plain_variable(node : JSON::Any?) : String?
          value = unwrap_node(node) || return
          object = value.as_h? || return
          return unless object["kind"]?.try(&.as_s?) == "DeclRefExpr"
          reference = object["referencedDecl"]?.try(&.as_h?) || return
          kind = reference["kind"]?.try(&.as_s?)
          return unless kind && kind.in?({"VarDecl", "ParmVarDecl"})
          reference["name"]?.try(&.as_s?)
        end

        private def unwrap_node(node : JSON::Any?) : JSON::Any?
          value = node || return
          object = value.as_h? || return value
          kind = object["kind"]?.try(&.as_s?)
          if kind && kind.in?({"ParenExpr", "ImplicitCastExpr", "CStyleCastExpr"})
            return unwrap_node(object["inner"]?.try(&.as_a?).try(&.first?))
          end
          value
        end

        private def address_of_plain_variable(node : JSON::Any?) : String?
          inner = unwrap_node(node) || return
          object = inner.as_h? || return
          return unless object["kind"]?.try(&.as_s?) == "UnaryOperator" && object["opcode"]?.try(&.as_s?) == "&"
          plain_variable(object["inner"]?.try(&.as_a?).try(&.first?))
        end

        private def pointer_argument?(node : JSON::Any?) : Bool
          inner = unwrap_node(node) || return false
          object = inner.as_h? || return false
          kind = object["kind"]?.try(&.as_s?)
          return false if kind && kind.in?({"StringLiteral", "IntegerLiteral"})
          type = object["type"]?.try(&.as_h?).try(&.["qualType"]?).try(&.as_s?) || ""
          type.includes?('*')
        end

        private def terminates?(node : JSON::Any) : Bool
          object = node.as_h? || return false
          kind = object["kind"]?.try(&.as_s?)
          return true if kind && kind.in?({"ReturnStmt", "GotoStmt", "BreakStmt", "ContinueStmt"})
          return true if kind == "CallExpr" && noreturn_call?(object)
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          if kind == "CompoundStmt"
            return children.any? { |child| terminates?(child) }
          end
          if kind == "IfStmt"
            return false if children.size < 2
            then_term = terminates?(children[1])
            else_term = children[2]?.try { |child| terminates?(child) } || false
            return then_term && else_term
          end
          false
        end

        private def noreturn_call?(object : Hash(String, JSON::Any)) : Bool
          children = object["inner"]?.try(&.as_a?) || return false
          name = referenced_name(children.first?)
          name ? NORETURN_CALLS.includes?(name) : false
        end

        private def referenced_name(node : JSON::Any?) : String?
          value = node || return
          object = value.as_h? || return
          if reference = object["referencedDecl"]?.try(&.as_h?)
            name = reference["name"]?.try(&.as_s?)
            return name if name
          end
          object["inner"]?.try(&.as_a?).try &.each do |child|
            if name = referenced_name(child)
              return name
            end
          end
          nil
        end

        private def record_if(object : Hash(String, JSON::Any), function : String, path : String, pre : Array(PathCondition), found : Array(Clamp), unrecognised : Array(UnrecognisedClamp)) : Nil
          if clamp = clamp_for(object, function, path, pre)
            duplicate = found.any? { |seen| seen.shape == clamp.shape && seen.orig == clamp.orig && seen.pos == clamp.pos && seen.len == clamp.len }
            found << clamp unless duplicate
            return
          end
          reason = unrecognised_reason(object) || return
          return unless location = span_for(object, path)
          return if unrecognised.any? { |seen| seen.span == location }
          unrecognised << UnrecognisedClamp.new(function, location, reason)
        end

        # A statement that looks like a length clamp (one-statement then-branch
        # storing an integer difference into a local, no else) and whose
        # condition mentions one of the names the statement stores into or
        # reads.  A condition that names none of them, like `if (last)` or
        # `if (nargs < 3)`, is unrelated bookkeeping and stays silent.
        private def unrecognised_reason(object : Hash(String, JSON::Any)) : String?
          children = object["inner"]?.try(&.as_a?) || return
          return unless children.size == 2

          branch = single_statement(children[1]) || return
          target, value = assignment(branch) || return
          return unless value.op == ClampExpr::Op::Sub || value.op == ClampExpr::Op::Add

          left = value.left.try(&.var) || return
          right = value.right.try(&.var) || return
          names = [target, left.name, right.name]
          return unless mentions_variable?(children[0], names)

          # A comparison that names the clamp variables is a clamp candidate
          # whose shape is not one of the two forms; one that names none of the
          # variables is a generic guard and stays silent.
          "the condition does not bound #{target} the way the stored value does"
        end

        private def mentions_variable?(node : JSON::Any, names : Array(String)) : Bool
          object = node.as_h? || return false
          if object["kind"]?.try(&.as_s?) == "DeclRefExpr"
            name = object["referencedDecl"]?.try(&.as_h?).try(&.["name"]?).try(&.as_s?)
            return names.includes?(name) if name
          end
          object["inner"]?.try(&.as_a?).try(&.any? { |child| mentions_variable?(child, names) }) || false
        end

        private def clamp_for(object : Hash(String, JSON::Any), function : String, path : String, pre : Array(PathCondition)) : Clamp?
          children = object["inner"]?.try(&.as_a?) || return
          return unless children.size == 2
          condition = expr(children[0]) || return
          branch = single_statement(children[1]) || return
          assigned = assignment(branch) || return
          target, value = assigned
          return unless value.op == ClampExpr::Op::Add || value.op == ClampExpr::Op::Sub
          orig = value.left.try(&.var) || return
          pos = value.right.try(&.var) || return
          form = shape_for(condition, orig.name, pos.name, target) || return
          location = span_for(object, path) || return
          preconditions = relevant_preconditions(pre, orig.name, pos.name, target)
          Clamp.new(function, form[:shape], orig.name, pos.name, target, location, preconditions, form[:condition])
        end

        # The additive check is `orig < pos + len` and the subtractive one
        # `len > orig - pos`; both store `orig - pos` into `len`.  A form is
        # accepted when it is equivalent after reordering operands, swapping a
        # comparison's sides, folding the same constant into both sides, using
        # a non-strict comparison, or combining the check with another disjunct.
        private def shape_for(condition : ClampExpr, orig : String, pos : String, target : String) : NamedTuple(shape: Clamp::Shape, condition: ClampExpr?)?
          disjuncts(condition).each do |disjunct|
            [disjunct, flipped(disjunct)].each do |form|
              if additive_check?(form, orig, pos, target)
                return {shape: Clamp::Shape::Additive, condition: condition_override(condition, disjunct)}
              end
              if subtractive_check?(form, orig, pos, target)
                return {shape: Clamp::Shape::Subtractive, condition: condition_override(condition, disjunct)}
              end
              if reordered_subtractive_check?(form, orig, pos, target)
                return {shape: Clamp::Shape::Subtractive, condition: condition}
              end
            end
          end
          nil
        end

        # The same subtractive check with the clamped value moved inside the
        # subtraction: `orig - target < pos` reads as `target > orig - pos`.
        # The emitted condition stays the source form because wrapping can make
        # the two comparisons differ.
        private def reordered_subtractive_check?(condition : ClampExpr, orig : String, pos : String, target : String) : Bool
          return false unless condition.op.in?({ClampExpr::Op::Lt, ClampExpr::Op::Le})
          left = condition.left
          right = condition.right
          return false unless left && right
          return false unless right.var.try(&.name) == pos
          return false unless left.op == ClampExpr::Op::Sub
          left.left.try(&.var).try(&.name) == orig && left.right.try(&.var).try(&.name) == target
        end

        # The source condition must be emitted when the model condition is not
        # the same comparison: a disjunction, or a non-strict comparison.
        private def condition_override(condition : ClampExpr, disjunct : ClampExpr) : ClampExpr?
          return condition if condition.op == ClampExpr::Op::Or
          return condition if disjunct.op.in?({ClampExpr::Op::Le, ClampExpr::Op::Ge})
          nil
        end

        private def disjuncts(condition : ClampExpr) : Array(ClampExpr)
          return [condition] unless condition.op == ClampExpr::Op::Or
          result = [] of ClampExpr
          condition.left.try { |left| result.concat(disjuncts(left)) }
          condition.right.try { |right| result.concat(disjuncts(right)) }
          result
        end

        # Swaps `<` and `>` and their operands, so `a - b < c` reads as `c > a - b`.
        private def flipped(condition : ClampExpr) : ClampExpr
          op = case condition.op
               when ClampExpr::Op::Lt then ClampExpr::Op::Gt
               when ClampExpr::Op::Gt then ClampExpr::Op::Lt
               when ClampExpr::Op::Le then ClampExpr::Op::Ge
               when ClampExpr::Op::Ge then ClampExpr::Op::Le
               else                        return condition
               end
          ClampExpr.new(op, "", condition.right, condition.left)
        end

        # The constant an expression adds to the named operand: `name` is 0,
        # `name + 5` is 5, `5 + name` is 5; nil when the expression is not that
        # form.
        private def constant_of(expr : ClampExpr, name : String) : Int64?
          return 0_i64 if expr.var.try(&.name) == name
          return unless expr.op == ClampExpr::Op::Add

          left = expr.left
          right = expr.right
          return unless left && right
          return right.lit if left.var.try(&.name) == name
          return left.lit if right.var.try(&.name) == name
          nil
        end

        # The constant an expression adds to the subtraction `orig - pos`, or
        # nil when it is not that subtraction possibly offset.
        private def difference_offset(expr : ClampExpr, orig : String, pos : String) : Int64?
          return 0_i64 if difference?(expr, orig, pos)
          return unless expr.op == ClampExpr::Op::Add

          left = expr.left
          right = expr.right
          return unless left && right
          offset_of_pair(left, right, orig, pos)
        end

        # A constant folded into either side of the subtraction, or a negation
        # written as `orig + -pos` or `-pos + orig`.
        private def offset_of_pair(left : ClampExpr, right : ClampExpr, orig : String, pos : String) : Int64?
          return right.lit if difference?(left, orig, pos) && right.lit
          return left.lit if difference?(right, orig, pos) && left.lit
          return 0_i64 if negated?(left, pos) && right.var.try(&.name) == orig
          return 0_i64 if left.var.try(&.name) == orig && negated?(right, pos)

          nil
        end

        # True for `-name` written as a negation of the named variable.
        private def negated?(expr : ClampExpr, name : String) : Bool
          expr.op == ClampExpr::Op::Neg && expr.left.try(&.var).try(&.name) == name
        end

        private def difference?(expr : ClampExpr, orig : String, pos : String) : Bool
          return false unless expr.op == ClampExpr::Op::Sub

          return false unless expr.left.try(&.var).try(&.name) == orig

          right = expr.right
          return false unless right
          right.var.try(&.name) == pos || negated?(right, pos)
        end

        # The constant folded into a sum of the two named operands in either
        # order, or nil when `expr` is not that sum.
        private def sum_offset(expr : ClampExpr, first : String, second : String) : Int64?
          return unless expr.op == ClampExpr::Op::Add

          left = expr.left
          right = expr.right
          return unless left && right
          first_left = constant_of(left, first)
          second_right = constant_of(right, second)
          return first_left if first_left && first_left == second_right

          second_left = constant_of(left, second)
          first_right = constant_of(right, first)
          return second_left if second_left && second_left == first_right

          nil
        end

        private def additive_check?(condition : ClampExpr, orig : String, pos : String, target : String) : Bool
          return false unless condition.op.in?({ClampExpr::Op::Lt, ClampExpr::Op::Le})

          left = condition.left
          right = condition.right
          return false unless left && right
          left_offset = constant_of(left, orig) || return false
          right_offset = right.op == ClampExpr::Op::Add ? sum_offset(right, pos, target) : nil
          right_offset == left_offset
        end

        private def subtractive_check?(condition : ClampExpr, orig : String, pos : String, target : String) : Bool
          return false unless condition.op.in?({ClampExpr::Op::Gt, ClampExpr::Op::Ge})

          left = condition.left
          right = condition.right
          return false unless left && right
          left_offset = constant_of(left, target)
          right_offset = difference_offset(right, orig, pos)
          !left_offset.nil? && left_offset == right_offset
        end

        private def single_statement(node : JSON::Any) : JSON::Any?
          object = node.as_h? || return
          return node unless object["kind"]?.try(&.as_s?) == "CompoundStmt"
          children = object["inner"]?.try(&.as_a?) || return
          children.size == 1 ? children.first : nil
        end

        private def assignment(node : JSON::Any) : {String, ClampExpr}?
          object = node.as_h? || return
          return unless object["kind"]?.try(&.as_s?) == "BinaryOperator"
          return unless object["opcode"]?.try(&.as_s?) == "="
          children = object["inner"]?.try(&.as_a?) || return
          return unless children.size == 2
          target = expr(children[0]) || return
          name = target.var || return
          value = expr(children[1]) || return
          {name.name, value}
        end

        # An integer expression over named locals.  Parentheses and implicit
        # casts are transparent; anything else is outside the subset.
        private def expr(node : JSON::Any) : ClampExpr?
          object = node.as_h? || return
          case object["kind"]?.try(&.as_s?)
          when "ParenExpr", "ImplicitCastExpr", "CStyleCastExpr"
            child = object["inner"]?.try(&.as_a?).try(&.first?)
            child.try { |value| expr(value) }
          when "DeclRefExpr"
            variable(object)
          when "IntegerLiteral"
            literal(object)
          when "UnaryOperator"
            unary(object)
          when "BinaryOperator"
            binary_expr(object)
          end
        end

        private def literal(object : Hash(String, JSON::Any)) : ClampExpr?
          text = object["value"]?.try(&.as_s?) || return
          value = text.to_i64?
          value ? ClampExpr.new(ClampExpr::Op::Lit, "", literal: value) : nil
        end

        # A named local is a clamp operand only when its type is an integer:
        # pointer difference such as `pend < p + n` has the same shape and a
        # different meaning, so it is left out instead of refuted.
        private def variable(object : Hash(String, JSON::Any)) : ClampExpr?
          name = object["referencedDecl"]?.try(&.as_h?).try(&.["name"]?).try(&.as_s?) || return
          type = object["type"]?.try(&.as_h?).try(&.["qualType"]?).try(&.as_s?) || return
          return if type.includes?('*')
          ClampExpr.new(ClampExpr::Op::Var, name)
        end

        private def unary(object : Hash(String, JSON::Any)) : ClampExpr?
          opcode = object["opcode"]?.try(&.as_s?)
          op = case opcode
               when "-" then ClampExpr::Op::Neg
               when "!" then ClampExpr::Op::Not
               else          return
               end
          children = object["inner"]?.try(&.as_a?) || return
          return unless children.size == 1
          child = expr(children[0]) || return
          ClampExpr.new(op, "", left: child)
        end

        private def binary_expr(object : Hash(String, JSON::Any)) : ClampExpr?
          op = binary_op(object["opcode"]?.try(&.as_s?)) || return
          parts = object["inner"]?.try(&.as_a?) || return
          return unless parts.size == 2
          left = expr(parts[0]) || return
          right = expr(parts[1]) || return
          ClampExpr.new(op, "", left, right)
        end

        private def binary_op(opcode : String?) : ClampExpr::Op?
          case opcode
          when "+"  then ClampExpr::Op::Add
          when "-"  then ClampExpr::Op::Sub
          when "<"  then ClampExpr::Op::Lt
          when "<=" then ClampExpr::Op::Le
          when ">"  then ClampExpr::Op::Gt
          when ">=" then ClampExpr::Op::Ge
          when "==" then ClampExpr::Op::Eq
          when "!=" then ClampExpr::Op::Ne
          when "&&" then ClampExpr::Op::And
          when "||" then ClampExpr::Op::Or
          end
        end

        # The expansion location wins over the spelling one, so a clamp inside a
        # macro reports the C file the reviewer can open.
        private def span_for(object : Hash(String, JSON::Any), fallback : String) : IR::SourceSpan?
          range = object["range"]?.try(&.as_h?)
          begin_node = range.try(&.["begin"]?).try(&.as_h?) || object["loc"]?.try(&.as_h?)
          return unless begin_node
          candidates = ["expansionLoc", "spellingLoc"].compact_map { |key| begin_node[key]?.try(&.as_h?) }
          candidates << begin_node
          candidates.each do |loc|
            line = loc["line"]?.try(&.as_i?)
            col = loc["col"]?.try(&.as_i?)
            next unless line && col
            file = loc["file"]?.try(&.as_s?) || fallback
            return IR::SourceSpan.new(file, line.to_i, col.to_i, line.to_i, col.to_i + 1)
          end
          nil
        rescue
          nil
        end
      end
    end
  end
end
