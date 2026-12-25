module Tartan
  module Contracts
    # Executable mirror of the Lean declaration checker in `Tartan.Decl`.
    #
    # `check` returns `nil` when the kernel type is accepted by the declaration
    # and a `Reason` naming the first disagreement otherwise.  The Lean module
    # proves `check = none ↔ Meaning`, so the Crystal checker and the proof
    # share the same supported fragment: primitives, nominals, unions and
    # tuples.  The text parser stays outside that contract and is checked
    # separately by the converter tests.
    module DeclCheck
      extend self

      # A concrete reason a type was rejected.  `to_s` is the diagnostic shown
      # when a declaration cannot be used, so the failure names the offending
      # shape instead of a bare boolean.
      abstract class Reason
        abstract def to_s(io : IO) : Nil
      end

      class BotReason < Reason
        getter actual : IR::Type

        def initialize(@actual : IR::Type)
        end

        def to_s(io : IO) : Nil
          io << "bot accepts no type, got " << @actual.to_lean
        end
      end

      class MismatchReason < Reason
        getter expected : IR::Type
        getter actual : IR::Type

        def initialize(@expected : IR::Type, @actual : IR::Type)
        end

        def to_s(io : IO) : Nil
          io << "expected " << @expected.to_lean << ", got " << @actual.to_lean
        end
      end

      class NominalNameReason < Reason
        getter expected : String
        getter actual : String

        def initialize(@expected : String, @actual : String)
        end

        def to_s(io : IO) : Nil
          io << "expected nominal " << @expected.inspect << ", got " << @actual.inspect
        end
      end

      class NominalArityReason < Reason
        getter expected : Int32
        getter actual : Int32

        def initialize(@expected : Int32, @actual : Int32)
        end

        def to_s(io : IO) : Nil
          io << "expected " << @expected << " type arguments, got " << @actual
        end
      end

      class TupleArityReason < Reason
        getter expected : Int32
        getter actual : Int32

        def initialize(@expected : Int32, @actual : Int32)
        end

        def to_s(io : IO) : Nil
          io << "expected tuple of " << @expected << " elements, got " << @actual
        end
      end

      class ElementReason < Reason
        getter index : Int32
        getter reason : Reason

        def initialize(@index : Int32, @reason : Reason)
        end

        def to_s(io : IO) : Nil
          io << "argument " << @index << ": " << @reason
        end
      end

      class UnionReason < Reason
        getter reasons : Array(Reason)

        def initialize(@reasons : Array(Reason))
        end

        def to_s(io : IO) : Nil
          io << "no union member accepted the type"
        end
      end

      # `nil` means the declaration accepts the type.  `decl` and `actual` must
      # be normalized IR types; `SelfTy` and `Top` are accepted by the Lean
      # checker, while `Bot` has no accepted type.
      def check(decl : IR::Type, actual : IR::Type) : Reason?
        d = decl.normalize
        t = actual.normalize
        case d
        when IR::Type::Bot
          BotReason.new(t)
        when IR::Type::Top, IR::Type::SelfTy
          nil
        when IR::Type::NilTy, IR::Type::BoolTy, IR::Type::IntTy, IR::Type::FloatTy, IR::Type::StringTy, IR::Type::SymbolTy
          primitive(d, t)
        when IR::Type::Nominal
          check_nominal(d, t)
        when IR::Type::Union
          check_union(d, t)
        when IR::Type::Tuple
          check_tuple(d, t)
        else
          unsupported(d, t)
        end
      end

      private def primitive(decl : IR::Type, actual : IR::Type) : Reason?
        return if decl.class == actual.class
        MismatchReason.new(decl, actual)
      end

      # Intersections, procedure types and records are outside the supported
      # declaration fragment, matching Lean's `DeclTy`.
      private def unsupported(decl : IR::Type, actual : IR::Type) : Reason?
        MismatchReason.new(decl, actual)
      end

      private def check_union(decl : IR::Type::Union, actual : IR::Type) : Reason?
        reasons = decl.members.map { |member| check(member, actual) }
        return if reasons.any?(Nil)
        UnionReason.new(reasons.compact)
      end

      private def check_nominal(decl : IR::Type::Nominal, actual : IR::Type) : Reason?
        unless actual.is_a?(IR::Type::Nominal)
          return MismatchReason.new(decl, actual)
        end
        return NominalNameReason.new(decl.name, actual.name) unless decl.name == actual.name
        return NominalArityReason.new(decl.args.size, actual.args.size) unless decl.args.size == actual.args.size
        check_list(decl.args, actual.args)
      end

      private def check_tuple(decl : IR::Type::Tuple, actual : IR::Type) : Reason?
        unless actual.is_a?(IR::Type::Tuple)
          return MismatchReason.new(decl, actual)
        end
        return TupleArityReason.new(decl.elems.size, actual.elems.size) unless decl.elems.size == actual.elems.size
        check_list(decl.elems, actual.elems)
      end

      private def check_list(decls : Array(IR::Type), actuals : Array(IR::Type)) : Reason?
        decls.each_with_index do |decl, index|
          reason = check(decl, actuals[index])
          return ElementReason.new(index, reason) if reason
        end
        nil
      end

      # Render a rejection reason for a diagnostic line.
      def describe(reason : Reason?) : String
        reason ? reason.to_s : "accepted"
      end
    end
  end
end
