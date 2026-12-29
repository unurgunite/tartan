require "json"
require "../../ir"

module Tartan
  module Frontends
    module CrubyC
      # An integer expression as the clamp recognition sees it: a named local,
      # or a binary `+`/`-`/`<`/`>` over further expressions.  Literals and any
      # other node do not parse, so a clamp the subset cannot read is not
      # recognised rather than approximated.
      class ClampExpr
        enum Op
          Var
          Add
          Sub
          Lt
          Gt
        end

        getter op : Op
        getter name : String
        getter left : ClampExpr?
        getter right : ClampExpr?

        def initialize(@op : Op, @name : String = "", @left : ClampExpr? = nil, @right : ClampExpr? = nil)
        end

        def var : ClampExpr?
          @op == Op::Var ? self : nil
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

      # Finds the clamps in one function body.  The walk is separate from the
      # guard walk in the parser: a clamp lives on its own, and reading the
      # statement directly keeps the guard state free of value tracking.
      module ClampScan
        extend self

        def in_function(node : JSON::Any, function : String, path : String) : Array(Clamp)
          found = [] of Clamp
          scan(node, function, path, found)
          found
        end

        private def scan(node : JSON::Any, function : String, path : String, found : Array(Clamp)) : Nil
          return unless object = node.as_h?
          if object["kind"]?.try(&.as_s?) == "IfStmt"
            if clamp = clamp_for(object, function, path)
              found << clamp unless found.any? { |seen| seen.shape == clamp.shape && seen.orig == clamp.orig && seen.pos == clamp.pos && seen.len == clamp.len }
            end
          end
          object["inner"]?.try(&.as_a?).try &.each { |child| scan(child, function, path, found) }
        end

        private def clamp_for(object : Hash(String, JSON::Any), function : String, path : String) : Clamp?
          children = object["inner"]?.try(&.as_a?) || return
          return unless children.size == 2
          condition = expr(children[0]) || return
          branch = single_statement(children[1]) || return
          assigned = assignment(branch) || return
          target, value = assigned
          return unless value.op == ClampExpr::Op::Sub
          orig = value.left.try(&.var) || return
          pos = value.right.try(&.var) || return
          shape = shape_for(condition, orig.name, pos.name, target) || return
          location = span_for(object, path) || return
          Clamp.new(function, shape, orig.name, pos.name, target, location)
        end

        # The additive check names `orig < pos + len` and the subtractive one
        # `len > orig - pos`.  Both store `orig - pos` into `len`.
        private def shape_for(condition : ClampExpr, orig : String, pos : String, target : String) : Clamp::Shape?
          return Clamp::Shape::Additive if additive_check?(condition, orig, pos, target)
          return Clamp::Shape::Subtractive if subtractive_check?(condition, orig, pos, target)
          nil
        end

        private def additive_check?(condition : ClampExpr, orig : String, pos : String, target : String) : Bool
          return false unless condition.op == ClampExpr::Op::Lt
          left = condition.left.try(&.var)
          right = condition.right
          return false unless left && left.name == orig
          return false unless right && right.op == ClampExpr::Op::Add
          right.left.try(&.var).try(&.name) == pos && right.right.try(&.var).try(&.name) == target
        end

        private def subtractive_check?(condition : ClampExpr, orig : String, pos : String, target : String) : Bool
          return false unless condition.op == ClampExpr::Op::Gt
          left = condition.left.try(&.var)
          right = condition.right
          return false unless left && left.name == target
          return false unless right && right.op == ClampExpr::Op::Sub
          right.left.try(&.var).try(&.name) == orig && right.right.try(&.var).try(&.name) == pos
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
          when "BinaryOperator"
            binary_expr(object)
          end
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
