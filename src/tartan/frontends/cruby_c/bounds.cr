require "json"
require "../../ir"

module Tartan
  module Frontends
    module CrubyC
      # An element access `RARRAY_AREF(array, index)` found in a C body, with
      # the length local it is checked against, if any.  The recogniser only
      # accepts an index that is an integer local, so pointer arithmetic that
      # looks similar is left out.
      struct BoundsAccess
        getter function : String
        getter array : String
        getter index : String
        getter length : String?
        getter span : IR::SourceSpan

        def initialize(
          @function : String,
          @array : String,
          @index : String,
          @length : String?,
          @span : IR::SourceSpan,
        )
        end

        # A guarded access has `0 <= index < length` on the path reaching it.
        def guarded? : Bool
          !@length.nil?
        end
      end

      # Finds `RARRAY_AREF(ary, i)` calls.  A call is guarded when an enclosing
      # `if` rejects `i < 0` and `len <= i` with a branch that returns or
      # raises, and `len` is the function's `RARRAY_LEN` local.
      module BoundsScan
        extend self

        # A local bound proved by a rejecting condition: `index` is known
        # non-negative, and `index` is known below `length` (the local holding
        # `RARRAY_LEN(array)`).
        private struct GuardSet
          getter index : String
          getter length : String?
          getter array : String?

          def initialize(@index : String, @length : String? = nil, @array : String? = nil)
          end
        end

        def in_function(node : JSON::Any, function : String, path : String) : Array(BoundsAccess)
          found = [] of BoundsAccess
          lengths = Hash(String, String).new # length local -> array variable
          scan(node, function, path, [] of GuardSet, lengths, found)
          found
        end

        private def scan(
          node : JSON::Any,
          function : String,
          path : String,
          guards : Array(GuardSet),
          lengths : Hash(String, String),
          found : Array(BoundsAccess),
        ) : Nil
          object = node.as_h? || return
          case object["kind"]?.try(&.as_s?)
          when "DeclStmt"     then record_lengths(object, lengths)
          when "IfStmt"       then return scan_if(object, function, path, guards, lengths, found)
          when "CompoundStmt" then return scan_compound(object, function, path, guards, lengths, found)
          when "CallExpr"     then record_access(object, function, path, guards, lengths, found)
          end
          children = object["inner"]?.try(&.as_a?)
          children.try &.each { |child| scan(child, function, path, guards, lengths, found) }
        end

        # The guard holds in the surviving branch and, when the then branch
        # leaves the function, for the statements after the if as well.
        private def scan_if(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          guards : Array(GuardSet),
          lengths : Hash(String, String),
          found : Array(BoundsAccess),
        ) : Nil
          inner_guards = guards + guards_from(object, lengths)
          children = object["inner"]?.try(&.as_a?) || return
          children.each_with_index do |child, index|
            next if index == 0
            scan(child, function, path, inner_guards, lengths, found)
          end
        end

        private def scan_compound(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          guards : Array(GuardSet),
          lengths : Hash(String, String),
          found : Array(BoundsAccess),
        ) : Nil
          current = guards
          inner = object["inner"]?.try(&.as_a?) || return
          inner.each do |child|
            scan(child, function, path, current, lengths, found)
            current += guards_from_if(child, lengths)
          end
        end

        private def record_access(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          guards : Array(GuardSet),
          lengths : Hash(String, String),
          found : Array(BoundsAccess),
        ) : Nil
          access = access_for(object, function, path, guards, lengths) || return
          return if found.any? { |seen| seen.function == access.function && seen.span == access.span }
          found << access
        end

        private def guards_from_if(node : JSON::Any, lengths : Hash(String, String)) : Array(GuardSet)
          object = node.as_h? || return [] of GuardSet
          return [] of GuardSet unless object["kind"]?.try(&.as_s?) == "IfStmt"
          guards_from(object, lengths)
        end

        # `long len = RARRAY_LEN(ary);` ties a length local to the array.
        private def record_lengths(object : Hash(String, JSON::Any), lengths : Hash(String, String)) : Nil
          children = object["inner"]?.try(&.as_a?) || return
          children.each do |child|
            var = child.as_h? || next
            name = var["name"]?.try(&.as_s?) || next
            type = var["type"]?.try(&.as_h?).try(&.["qualType"]?).try(&.as_s?) || ""
            next if type.includes?('*')
            init = var["inner"]?.try(&.as_a?).try(&.first?)
            next unless init
            if array = rarray_len_argument(init)
              lengths[name] = array
            end
          end
        end

        private def rarray_len_argument(node : JSON::Any) : String?
          object = node.as_h? || return
          case object["kind"]?.try(&.as_s?)
          when "ImplicitCastExpr", "ParenExpr", "CStyleCastExpr"
            child = object["inner"]?.try(&.as_a?).try(&.first?)
            child.try { |value| rarray_len_argument(value) }
          when "CallExpr"
            children = object["inner"]?.try(&.as_a?) || return
            callee = callee_name(children.first?) || return
            return unless callee == "rarray_len" || callee == "rb_array_len"
            args = children[1..]? || [] of JSON::Any
            return unless args.size == 1
            var_name(args.first)
          end
        end

        # An `if` whose branch leaves the function guards the code after it:
        # `if (i < 0 || len <= i) return ...;` proves `0 <= i < len` afterwards.
        private def guards_from(object : Hash(String, JSON::Any), lengths : Hash(String, String)) : Array(GuardSet)
          children = object["inner"]?.try(&.as_a?) || return [] of GuardSet
          return [] of GuardSet unless children.size >= 2
          return [] of GuardSet unless terminates?(children[1])
          guards = [] of GuardSet
          collect_guard(children[0], lengths, guards)
          guards
        end

        # Collects the facts a rejecting condition implies: both sides of `||`
        # and each comparing term.
        private def collect_guard(node : JSON::Any, lengths : Hash(String, String), guards : Array(GuardSet)) : Nil
          object = node.as_h? || return
          case object["kind"]?.try(&.as_s?)
          when "ParenExpr", "ImplicitCastExpr", "CStyleCastExpr"
            child = object["inner"]?.try(&.as_a?).try(&.first?)
            child.try { |value| collect_guard(value, lengths, guards) }
          when "BinaryOperator"
            opcode = object["opcode"]?.try(&.as_s?)
            children = object["inner"]?.try(&.as_a?) || return
            return unless children.size == 2
            if opcode == "||"
              collect_guard(children[0], lengths, guards)
              collect_guard(children[1], lengths, guards)
            elsif (opcode == "<" || opcode == "<=") && opcode
              add_comparison(children[0], children[1], opcode, lengths, guards)
            end
          end
        end

        # Rejects `index < 0` (low bound) or `length <= index` (high bound).
        private def add_comparison(
          left_node : JSON::Any,
          right_node : JSON::Any,
          opcode : String,
          lengths : Hash(String, String),
          guards : Array(GuardSet),
        ) : Nil
          left = integer_operand(left_node)
          right = integer_operand(right_node)
          return unless left && right
          if guard = low_guard(left, right, opcode)
            guards << guard
          elsif guard = high_guard(left, right, opcode, lengths)
            guards << guard
          end
        end

        private def low_guard(left : (String | Int64), right : (String | Int64), opcode : String) : GuardSet?
          return unless opcode == "<"
          return GuardSet.new(left) if left.is_a?(String) && right.is_a?(Int64) && right == 0
          return GuardSet.new(right) if left.is_a?(Int64) && left == 0 && right.is_a?(String)
          nil
        end

        private def high_guard(
          left : (String | Int64),
          right : (String | Int64),
          opcode : String,
          lengths : Hash(String, String),
        ) : GuardSet?
          return unless opcode == "<=" && left.is_a?(String) && right.is_a?(String)
          array = lengths[left]? || return
          GuardSet.new(right, left, array)
        end

        private def integer_operand(node : JSON::Any) : (String | Int64)?
          object = node.as_h? || return
          case object["kind"]?.try(&.as_s?)
          when "ParenExpr", "ImplicitCastExpr", "CStyleCastExpr"
            child = object["inner"]?.try(&.as_a?).try(&.first?)
            child.try { |value| integer_operand(value) }
          when "IntegerLiteral"
            object["value"]?.try(&.as_s?).try(&.to_i64?)
          when "DeclRefExpr"
            var_name(node)
          end
        end

        private def access_for(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          guards : Array(GuardSet),
          lengths : Hash(String, String),
        ) : BoundsAccess?
          return unless object["kind"]?.try(&.as_s?) == "CallExpr"
          args = access_arguments(object) || return
          array = var_name(args[0]) || return
          index = var_name(args[1]) || return
          length = lengths.key_for?(array)
          guarded = guarded?(guards, array, index, length)
          location = span_for(object, path) || return
          BoundsAccess.new(function, array, index, guarded ? length : nil, location)
        end

        # The two arguments of `RARRAY_AREF(array, index)`.
        private def access_arguments(object : Hash(String, JSON::Any)) : Array(JSON::Any)?
          children = object["inner"]?.try(&.as_a?) || return
          callee = callee_name(children.first?) || return
          return unless callee == "RARRAY_AREF" || callee == "rb_ary_aref" || callee == "rarray_aref"
          args = children[1..]? || [] of JSON::Any
          args.size == 2 ? args : nil
        end

        private def guarded?(guards : Array(GuardSet), array : String, index : String, length : String?) : Bool
          low = guards.any? { |guard| guard.index == index && guard.length.nil? }
          high = !!length && guards.any? { |guard| guard.index == index && guard.length == length && guard.array == array }
          low && high
        end

        private def callee_name(node : JSON::Any?) : String?
          object = node.try(&.as_h?) || return
          case object["kind"]?.try(&.as_s?)
          when "DeclRefExpr"
            object["referencedDecl"]?.try(&.as_h?).try(&.["name"]?).try(&.as_s?)
          when "ImplicitCastExpr"
            child = object["inner"]?.try(&.as_a?).try(&.first?)
            child.try { |value| callee_name(value) }
          end
        end

        private def var_name(node : JSON::Any) : String?
          object = node.as_h? || return
          case object["kind"]?.try(&.as_s?)
          when "ParenExpr", "ImplicitCastExpr", "CStyleCastExpr"
            child = object["inner"]?.try(&.as_a?).try(&.first?)
            child.try { |value| var_name(value) }
          when "DeclRefExpr"
            name = object["referencedDecl"]?.try(&.as_h?).try(&.["name"]?).try(&.as_s?) || return
            type = object["type"]?.try(&.as_h?).try(&.["qualType"]?).try(&.as_s?) || ""
            return if type.includes?('*')
            name
          end
        end

        private def terminates?(node : JSON::Any) : Bool
          object = node.as_h? || return false
          case object["kind"]?.try(&.as_s?)
          when "ReturnStmt"
            true
          when "CompoundStmt"
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            children.any? { |child| terminates?(child) }
          when "CallExpr"
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            name = callee_name(children.first?)
            name == "rb_raise" || name == "rb_bug" || name == "rb_exc_raise"
          else
            false
          end
        end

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
