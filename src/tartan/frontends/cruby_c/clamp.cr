require "json"
require "../../ir"

module Tartan
  module Frontends
    module CrubyC
      # An integer expression as the clamp recognition sees it: a named local,
      # an integer literal, a negation, or a binary `+`/`-`/`<`/`>` over further
      # expressions.  Any other node does not parse, so a clamp the subset
      # cannot read is not recognised rather than approximated.
      class ClampExpr
        enum Op
          Var
          Lit
          Add
          Sub
          Lt
          Gt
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
      end

      # A length clamp recognised in a C body: `if (cond) { len = a - b; }`
      # with no else branch.  `Additive` checks `orig < pos + len`, whose sum
      # can wrap in 64-bit signed arithmetic; `Subtractive` checks
      # `len > orig - pos`, which cannot.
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

        def initialize(@function : String, @shape : Shape, @orig : String, @pos : String, @len : String, @span : IR::SourceSpan)
        end

        # The condition as a Lean expression over `Int64`.
        def condition : String
          case @shape
          when Shape::Additive then "#{@orig} < #{@pos} + #{@len}"
          else                      "#{@len} > #{@orig} - #{@pos}"
          end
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

        def in_function(node : JSON::Any, function : String, path : String) : Array(Clamp)
          scan_all(node, function, path).clamps
        end

        # Scans one function once and returns both the recognised clamps and the
        # clamp-shaped statements whose shape or condition is outside the subset.
        def scan_all(node : JSON::Any, function : String, path : String) : {clamps: Array(Clamp), unrecognised: Array(UnrecognisedClamp)}
          found = [] of Clamp
          unrecognised = [] of UnrecognisedClamp
          scan(node, function, path, found, unrecognised)
          {clamps: found, unrecognised: unrecognised}
        end

        private def scan(node : JSON::Any, function : String, path : String, found : Array(Clamp), unrecognised : Array(UnrecognisedClamp)) : Nil
          return unless object = node.as_h?
          if object["kind"]?.try(&.as_s?) == "IfStmt"
            record_if(object, function, path, found, unrecognised)
          end
          object["inner"]?.try(&.as_a?).try &.each { |child| scan(child, function, path, found, unrecognised) }
        end

        private def record_if(object : Hash(String, JSON::Any), function : String, path : String, found : Array(Clamp), unrecognised : Array(UnrecognisedClamp)) : Nil
          if clamp = clamp_for(object, function, path)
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

        private def clamp_for(object : Hash(String, JSON::Any), function : String, path : String) : Clamp?
          children = object["inner"]?.try(&.as_a?) || return
          return unless children.size == 2
          condition = expr(children[0]) || return
          branch = single_statement(children[1]) || return
          assigned = assignment(branch) || return
          target, value = assigned
          return unless value.op == ClampExpr::Op::Add || value.op == ClampExpr::Op::Sub
          orig = value.left.try(&.var) || return
          pos = value.right.try(&.var) || return
          shape = shape_for(condition, orig.name, pos.name, target) || return
          location = span_for(object, path) || return
          Clamp.new(function, shape, orig.name, pos.name, target, location)
        end

        # The additive check is `orig < pos + len` and the subtractive one
        # `len > orig - pos`; both store `orig - pos` into `len`.  A form is
        # accepted when it is equivalent after reordering operands, swapping a
        # comparison's sides, or folding the same constant into both sides.
        private def shape_for(condition : ClampExpr, orig : String, pos : String, target : String) : Clamp::Shape?
          forms = [condition, flipped(condition)]
          return Clamp::Shape::Additive if forms.any? { |form| additive_check?(form, orig, pos, target) }
          return Clamp::Shape::Subtractive if forms.any? { |form| subtractive_check?(form, orig, pos, target) }
          nil
        end

        # Swaps `<` and `>` and their operands, so `a - b < c` reads as `c > a - b`.
        private def flipped(condition : ClampExpr) : ClampExpr
          op = case condition.op
               when ClampExpr::Op::Lt then ClampExpr::Op::Gt
               when ClampExpr::Op::Gt then ClampExpr::Op::Lt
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
          return false unless condition.op == ClampExpr::Op::Lt

          left = condition.left
          right = condition.right
          return false unless left && right
          left_offset = constant_of(left, orig) || return false
          right_offset = right.op == ClampExpr::Op::Add ? sum_offset(right, pos, target) : nil
          right_offset == left_offset
        end

        private def subtractive_check?(condition : ClampExpr, orig : String, pos : String, target : String) : Bool
          return false unless condition.op == ClampExpr::Op::Gt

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
          return unless object["opcode"]?.try(&.as_s?) == "-"
          children = object["inner"]?.try(&.as_a?) || return
          return unless children.size == 1
          child = expr(children[0]) || return
          ClampExpr.new(ClampExpr::Op::Neg, "", left: child)
        end

        private def binary_expr(object : Hash(String, JSON::Any)) : ClampExpr?
          opcode = object["opcode"]?.try(&.as_s?)
          op = case opcode
               when "+" then ClampExpr::Op::Add
               when "-" then ClampExpr::Op::Sub
               when "<" then ClampExpr::Op::Lt
               when ">" then ClampExpr::Op::Gt
               else          return
               end
          children = object["inner"]?.try(&.as_a?) || return
          return unless children.size == 2
          left = expr(children[0]) || return
          right = expr(children[1]) || return
          ClampExpr.new(op, "", left, right)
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
