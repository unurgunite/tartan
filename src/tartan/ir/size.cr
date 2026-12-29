require "./expr"

module Tartan
  module IR
    # Counts expression nodes in an IR tree.
    #
    # The count uses a work stack and a visited set, so a shared node is
    # counted once and a malformed cyclic tree cannot recurse forever.
    module Size
      extend self

      def nodes(expr : Expr) : Int64
        count = 0_i64
        seen = Set(UInt64).new
        stack = [] of Expr
        stack << expr
        until stack.empty?
          node = stack.pop
          id = node.object_id
          next if seen.includes?(id)
          seen << id
          count += 1
          children(node).each { |child| stack << child }
        end
        count
      end

      def method_nodes(method : Method) : Int64
        nodes(method.body) + method.params.size + method.hypotheses.size
      end

      # True when any node in the tree matches the predicate.
      def any?(expr : Expr, &predicate : Expr -> Bool) : Bool
        seen = Set(UInt64).new
        stack = [] of Expr
        stack << expr
        until stack.empty?
          node = stack.pop
          id = node.object_id
          next if seen.includes?(id)
          seen << id
          return true if predicate.call(node)
          children(node).each { |child| stack << child }
        end
        false
      end

      private def children(expr : Expr) : Array(Expr)
        case expr
        when Branch
          [expr.subject, expr.then_branch, expr.else_branch]
        when Call
          expr.args
        when Seq
          expr.exprs
        when Phi
          expr.incoming
        when Rescue
          [expr.body, expr.rescue_body]
        when Loop
          [expr.condition, expr.body]
        else
          value_children(expr)
        end
      end

      private def value_children(expr : Expr) : Array(Expr)
        case expr
        when Assign
          [expr.value]
        when Return
          [expr.value]
        when EqLiteral
          [expr.subject]
        when RespondsTo
          [expr.subject]
        when IvarWrite
          [expr.value]
        when Raise
          [expr.value]
        else
          [] of Expr
        end
      end
    end
  end
end
