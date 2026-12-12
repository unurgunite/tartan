require "./method"

module Tartan
  module IR
    # Structural validation for a translated method.  The validator checks
    # names, duplicate parameters, phi inputs, reachability/cycles and dangling
    # variable references.  It returns a list of human-readable errors.
    class Validator
      class ValidationError < Exception
      end

      getter errors : Array(String)

      def initialize(@method : Method)
        @errors = [] of String
        @bindings = Set(String).new
        @collecting = Set(UInt64).new
      end

      def validate : Array(String)
        reset
        @errors << "method name must not be empty" if @method.name.empty?
        if owner = @method.owner
          @errors << "method owner must not be empty" if owner.empty?
        end
        validate_params
        validate_hypotheses
        collect_bindings(@method.body)
        walk(@method.body, Set(UInt64).new)
        @errors.uniq!
        @errors
      end

      def valid? : Bool
        validate.empty?
      end

      def validate! : Nil
        found = validate
        unless found.empty?
          raise ValidationError.new(found.join("; "))
        end
      end

      private def reset : Nil
        @errors.clear
        @bindings.clear
        @collecting.clear
      end

      # Premises are part of the certificate, so a malformed one must fail here
      # rather than surface as an unreadable Lean module.
      private def validate_hypotheses : Nil
        seen = Set(String).new
        @method.hypotheses.each do |hypothesis|
          if hypothesis.symbol.empty?
            @errors << "hypothesis symbol must not be empty"
          elsif seen.includes?(hypothesis.id)
            @errors << "duplicate hypothesis: #{hypothesis.symbol}"
          else
            seen << hypothesis.id
          end
          @errors << "hypothesis proposition must not be empty" if hypothesis.lean_prop.empty?
        end
      end

      private def validate_params : Nil
        seen = Set(String).new
        @method.params.each do |param|
          if param.name.empty?
            @errors << "parameter name must not be empty"
          elsif seen.includes?(param.name)
            @errors << "duplicate parameter: #{param.name}"
          else
            seen << param.name
            @bindings << param.name
          end
        end
      end

      private def collect_bindings(expr : Expr) : Nil
        id = expr.object_id
        return if @collecting.includes?(id)
        @collecting << id

        case expr
        when Assign
          @bindings << expr.name
        when Phi
          @bindings << expr.name
        end
        each_child(expr) { |child| collect_bindings(child) }
      end

      private def walk(expr : Expr, visiting : Set(UInt64)) : Nil
        id = expr.object_id
        if visiting.includes?(id)
          @errors << "cyclic IR detected at #{expr.class}"
          return
        end

        visiting << id
        check_node(expr)
        each_child(expr) { |child| walk(child, visiting) }
        visiting.delete(id)
      end

      private def check_node(expr : Expr) : Nil
        check_names(expr)
        check_invariants(expr)
      end

      private def check_names(expr : Expr) : Nil
        case expr
        when Var
          check_bound(expr.name)
        when Assign
          check_name(expr.name, "assignment")
        when Call
          check_name(expr.callee, "call callee")
        when Phi
          check_name(expr.name, "phi")
        when RespondsTo
          check_name(expr.method_name, "responds_to method")
        when IvarRead, IvarWrite
          check_name(expr.name, "ivar")
        when GlobalRead, GlobalWrite
          check_name(expr.name, "global")
        when ConstantRead
          check_name(expr.name, "constant")
        end
      end

      private def check_invariants(expr : Expr) : Nil
        case expr
        when Branch
          if expr.predicate == Predicate::IsA && expr.test_type.nil?
            @errors << "IsA branch requires a test type"
          end
        when Phi
          @errors << "phi requires at least one incoming value" if expr.incoming.empty?
        when Rescue
          if (var = expr.rescue_var) && var.empty?
            @errors << "rescue variable must not be empty"
          end
        end
      end

      private def check_name(value : String, label : String) : Nil
        @errors << "#{label} name must not be empty" if value.empty?
      end

      private def check_bound(name : String) : Nil
        unless @bindings.includes?(name)
          @errors << "unbound variable: #{name}"
        end
      end

      private def each_child(expr : Expr, &) : Nil
        children(expr).each { |child| yield child }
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
