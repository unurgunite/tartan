require "./type"
require "./span"
require "./purity"

module Tartan
  module IR
    # Runtime predicates available to an ANF branch.
    enum Predicate
      IsA
      IsNil
      # Any other condition.  It selects a branch but refines no local, so the
      # branch type is the union of both sides.
      Truthy

      def to_lean : String
        case self
        when IsA
          "Tartan.IR.Predicate.IsA"
        when IsNil
          "Tartan.IR.Predicate.IsNil"
        when Truthy
          "Tartan.IR.Predicate.Truthy"
        end
      end
    end

    # A dynamically reconstructed symbol literal.  Crystal symbols cannot be
    # created at runtime, so JSON round-trips use this value object instead.
    struct SymbolLiteral
      getter name : String

      def initialize(@name : String)
      end

      def to_s(io : IO) : Nil
        io << @name
      end
    end

    alias LiteralValue = (Bool | Int32 | Int64 | Float64 | String | Symbol | SymbolLiteral)?

    # A-Normal Form expression.
    abstract class Expr
      # Optional source region attached by the frontend.
      property span : SourceSpan?

      abstract def static_type : Type
      abstract def purity : Purity

      # Attach a source span and return the node for fluent construction.
      def with_span(span : SourceSpan?) : self
        @span = span
        self
      end
    end

    # A typed literal.
    class Literal < Expr
      getter value : LiteralValue
      getter static_type : Type

      def initialize(@value : LiteralValue, static_type : Type? = nil)
        @static_type = static_type || Literal.type_of(@value)
      end

      def purity : Purity
        Purity::Pure
      end

      def self.type_of(value : LiteralValue) : Type
        case value
        when Nil
          Type::NilTy.new
        when Bool
          Type::BoolTy.new
        when Int32, Int64
          Type::IntTy.new
        when Float64
          Type::FloatTy.new
        when String
          Type::StringTy.new
        when Symbol, SymbolLiteral
          Type::SymbolTy.new
        else
          raise ArgumentError.new("unsupported literal: #{value.class}")
        end
      end
    end

    # A reference to a local binding.
    class Var < Expr
      getter name : String
      getter static_type : Type

      def initialize(@name : String, @static_type : Type)
      end

      def purity : Purity
        Purity::Pure
      end
    end

    # A local assignment.  ANF assignments are single-assignment in practice;
    # the node still models the binding explicitly so the emitter can preserve
    # source-level names.
    class Assign < Expr
      getter name : String
      getter value : Expr

      def initialize(@name : String, @value : Expr)
      end

      def static_type : Type
        @value.static_type
      end

      def purity : Purity
        @value.purity
      end
    end

    # A two-way branch with an `IsA` or `IsNil` predicate.
    class Branch < Expr
      getter predicate : Predicate
      getter subject : Expr
      getter test_type : Type?
      getter then_branch : Expr
      getter else_branch : Expr

      def initialize(
        @predicate : Predicate,
        @subject : Expr,
        @then_branch : Expr,
        @else_branch : Expr,
        @test_type : Type? = nil,
      )
        if @predicate == Predicate::IsA && @test_type.nil?
          raise ArgumentError.new("IsA branch requires a test type")
        end
      end

      def static_type : Type
        Type::Union.new([@then_branch.static_type, @else_branch.static_type])
      end

      def purity : Purity
        Purity.combine(@subject.purity, @then_branch.purity, @else_branch.purity)
      end
    end

    # A method call.  The callee signature supplies the static return type;
    # the effect defaults to `Opaque` because the callee body is not inlined.
    class Call < Expr
      getter callee : String
      getter args : Array(Expr)
      getter return_type : Type
      getter purity : Purity

      def initialize(
        @callee : String,
        args : Array(T),
        @return_type : Type,
        @purity : Purity = Purity::Opaque,
      ) forall T
        @args = args.map { |arg| arg.as(Expr) }
      end

      def static_type : Type
        @return_type
      end
    end

    # A method return.
    class Return < Expr
      getter value : Expr

      def initialize(@value : Expr)
      end

      def static_type : Type
        @value.static_type
      end

      def purity : Purity
        @value.purity
      end
    end

    # Expressions evaluated in order.  The value is the last expression, so
    # both the static type and the purity come from it.
    class Seq < Expr
      getter exprs : Array(Expr)

      def initialize(exprs : Array(T)) forall T
        @exprs = exprs.map { |expr| expr.as(Expr) }
        raise ArgumentError.new("seq requires at least one expression") if @exprs.empty?
      end

      def static_type : Type
        @exprs.last.static_type
      end

      def purity : Purity
        @exprs.map(&.purity).max_by?(&.rank) || Purity::Pure
      end
    end

    # An SSA merge point.  Every incoming value must be an expression with a
    # static type; the phi's type is the union of those types.
    class Phi < Expr
      getter name : String
      getter incoming : Array(Expr)

      def initialize(@name : String, incoming : Array(T)) forall T
        raise ArgumentError.new("phi name must not be empty") if @name.empty?
        @incoming = incoming.map { |value| value.as(Expr) }
        raise ArgumentError.new("phi requires at least one incoming value") if @incoming.empty?
      end

      def static_type : Type
        Type::Union.new(@incoming.map(&.static_type)).normalize
      end

      def purity : Purity
        @incoming.map(&.purity).max_by?(&.rank) || Purity::Pure
      end
    end

    # A comparison between an expression and a literal (`x == 1`).
    class EqLiteral < Expr
      getter subject : Expr
      getter literal : LiteralValue

      def initialize(@subject : Expr, @literal : LiteralValue)
      end

      def static_type : Type
        Type::BoolTy.new
      end

      def purity : Purity
        @subject.purity
      end
    end

    # A dynamic `respond_to?` check.  The check reads the receiver's method
    # table, so it is at least `ReadOnly`.
    class RespondsTo < Expr
      getter subject : Expr
      getter method_name : String

      def initialize(@subject : Expr, @method_name : String)
        raise ArgumentError.new("responds_to method name must not be empty") if @method_name.empty?
      end

      def static_type : Type
        Type::BoolTy.new
      end

      def purity : Purity
        Purity.combine(@subject.purity, Purity::ReadOnly)
      end
    end

    # A read of an instance variable.
    class IvarRead < Expr
      getter name : String
      getter static_type : Type

      def initialize(@name : String, @static_type : Type)
        raise ArgumentError.new("ivar name must not be empty") if @name.empty?
      end

      def purity : Purity
        Purity::ReadOnly
      end
    end

    # A write to an instance variable.
    class IvarWrite < Expr
      getter name : String
      getter value : Expr

      def initialize(@name : String, @value : Expr)
        raise ArgumentError.new("ivar name must not be empty") if @name.empty?
      end

      def static_type : Type
        @value.static_type
      end

      def purity : Purity
        Purity.combine(@value.purity, Purity::Stateful)
      end
    end

    # A read of a global.  A global is shared by the whole process rather than
    # owned by the class that writes it, so the file can answer only when it
    # wrote the global itself earlier in the same method, with nothing in
    # between that could run other code.
    class GlobalRead < Expr
      getter name : String
      getter static_type : Type

      def initialize(@name : String, @static_type : Type)
        raise ArgumentError.new("global name must not be empty") if @name.empty?
      end

      def purity : Purity
        Purity::ReadOnly
      end
    end

    # A write to a global.  The value is what the assignment evaluates to.
    class GlobalWrite < Expr
      getter name : String
      getter value : Expr

      def initialize(@name : String, @value : Expr)
        raise ArgumentError.new("global name must not be empty") if @name.empty?
      end

      def static_type : Type
        @value.static_type
      end

      def purity : Purity
        Purity.combine(@value.purity, Purity::Stateful)
      end
    end

    # A read of a constant.  The type comes from the constant's single
    # assignment in the file, and the generated theorem carries a premise that
    # the constant holds that type at runtime (ADR 0002).
    class ConstantRead < Expr
      getter name : String
      getter static_type : Type

      def initialize(@name : String, @static_type : Type)
        raise ArgumentError.new("constant name must not be empty") if @name.empty?
      end

      def purity : Purity
        Purity::ReadOnly
      end
    end

    # Raising an exception.  The node never returns normally, so its static
    # type is `Bot`; raising is a control effect and is classified `Stateful`.
    class Raise < Expr
      getter value : Expr

      def initialize(@value : Expr)
      end

      def static_type : Type
        Type::Bot.new
      end

      def purity : Purity
        Purity.combine(@value.purity, Purity::Stateful)
      end
    end

    # A rescue region.  The result type is the union of the protected body and
    # the rescue handler; catching an exception is a control effect.
    class Rescue < Expr
      getter body : Expr
      getter rescue_body : Expr
      getter exception_type : Type?
      getter rescue_var : String?
      getter caught : Array(String)
      getter? chained : Bool

      def initialize(
        @body : Expr,
        @rescue_body : Expr,
        @exception_type : Type? = nil,
        @rescue_var : String? = nil,
        @caught : Array(String) = [] of String,
        @chained : Bool = false,
      )
        if (var = @rescue_var) && var.empty?
          raise ArgumentError.new("rescue variable must not be empty")
        end
      end

      def static_type : Type
        Type::Union.new([@body.static_type, @rescue_body.static_type])
      end

      def purity : Purity
        Purity.combine(@body.purity, @rescue_body.purity, Purity::Stateful)
      end
    end

    # A loop.  The body may run zero times, so the static type always includes
    # `nil`; termination is not part of the purity lattice.
    class Loop < Expr
      getter condition : Expr
      getter body : Expr

      def initialize(@condition : Expr, @body : Expr)
      end

      def static_type : Type
        Type::Union.new([@body.static_type, Type::NilTy.new])
      end

      def purity : Purity
        Purity.combine(@condition.purity, @body.purity)
      end
    end
  end
end
