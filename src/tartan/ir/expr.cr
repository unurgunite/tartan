require "./type"

module Tartan
  module IR
    # Effect classification for ANF expressions and methods.
    #
    # Ordering is `Pure < ReadOnly < Stateful < Opaque`; combining two effects
    # yields the stronger one.
    enum Purity
      Pure
      ReadOnly
      Stateful
      Opaque

      def rank : Int32
        value
      end

      def combine(other : Purity) : Purity
        rank >= other.rank ? self : other
      end

      def self.combine(*purities : Purity) : Purity
        purities.max_by?(&.rank) || Purity::Pure
      end
    end

    # Runtime predicates available to an ANF branch.
    enum Predicate
      IsA
      IsNil

      def to_lean : String
        case self
        when IsA
          "Tartan.IR.Predicate.IsA"
        when IsNil
          "Tartan.IR.Predicate.IsNil"
        end
      end
    end

    alias LiteralValue = (Bool | Int32 | Int64 | Float64 | String | Symbol)?

    # A-Normal Form expression.
    abstract class Expr
      abstract def static_type : Type
      abstract def purity : Purity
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
        when Symbol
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
  end
end
