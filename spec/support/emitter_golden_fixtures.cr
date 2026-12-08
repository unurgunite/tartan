require "../../src/tartan"

module Tartan
  module SpecSupport
    # Shared emitter fixtures for the golden Lean modules and their spec.
    #
    # `scripts/generate_golden.cr` and the golden spec both use this file so a
    # fixture change is visible in exactly one place.
    module EmitterGoldenFixtures
      extend self

      alias Fixture = Tuple(String, Tartan::IR::Method)

      def all : Array(Fixture)
        [
          {"Refl", refl_fixture},
          {"Top", top_fixture},
          {"Bot", bot_fixture},
          {"UnionSup", union_sup_fixture},
          {"UnionElim", union_elim_fixture},
          {"InterElim", inter_elim_fixture},
          {"InterIntro", inter_intro_fixture},
          {"Nominal", nominal_fixture},
          {"Tuple", tuple_fixture},
          {"Proc", proc_fixture},
          {"Params", params_fixture},
          {"UnionWiden", union_widen_fixture},
          {"InterNarrow", inter_narrow_fixture},
          {"InterElimUnion", inter_elim_union_fixture},
          {"NestedUnion", nested_union_fixture},
          {"Hypothesis", hypothesis_fixture},
        ]
      end

      private def refl_fixture : Tartan::IR::Method
        method_for("refl", int_type, Tartan::IR::Literal.new(1))
      end

      private def top_fixture : Tartan::IR::Method
        method_for("top_result", Tartan::IR::Type::Top.new, Tartan::IR::Literal.new(1))
      end

      private def bot_fixture : Tartan::IR::Method
        method_for("bot_result", int_type, Tartan::IR::Raise.new(Tartan::IR::Literal.new("boom")))
      end

      private def union_sup_fixture : Tartan::IR::Method
        declared = union(int_type, string_type)
        method_for("union_sup", declared, Tartan::IR::Literal.new(1))
      end

      private def union_elim_fixture : Tartan::IR::Method
        inferred = union(int_type, string_type)
        declared = union(int_type, string_type, Tartan::IR::Type::FloatTy.new)
        method_for("union_elim", declared, Tartan::IR::Literal.new(1, inferred))
      end

      private def inter_elim_fixture : Tartan::IR::Method
        inferred = intersection(int_type, string_type)
        method_for("inter_elim", int_type, Tartan::IR::Literal.new(1, inferred))
      end

      private def inter_intro_fixture : Tartan::IR::Method
        inferred = intersection(int_type, string_type, Tartan::IR::Type::FloatTy.new)
        declared = intersection(int_type, string_type)
        method_for("inter_intro", declared, Tartan::IR::Literal.new(1, inferred))
      end

      private def nominal_fixture : Tartan::IR::Method
        inferred = nominal("Array", int_type)
        declared = nominal("Array", Tartan::IR::Type::Top.new)
        method_for("nominal", declared, Tartan::IR::Literal.new(1, inferred))
      end

      private def tuple_fixture : Tartan::IR::Method
        inferred = tuple(int_type)
        declared = tuple(Tartan::IR::Type::Top.new)
        method_for("tuple", declared, Tartan::IR::Literal.new(1, inferred))
      end

      private def proc_fixture : Tartan::IR::Method
        inferred = proc([Tartan::IR::Type::Top.new], int_type)
        declared = proc([int_type], Tartan::IR::Type::Top.new)
        method_for("proc", declared, Tartan::IR::Literal.new(1, inferred))
      end

      private def params_fixture : Tartan::IR::Method
        param = Tartan::IR::Parameter.new("_x", int_type)
        body = Tartan::IR::Return.new(Tartan::IR::Var.new("_x", int_type))
        method_for("params", int_type, body, [param])
      end

      # Composite rule coverage: the cases below need a chained proof rather
      # than a single constructor.
      private def union_widen_fixture : Tartan::IR::Method
        inferred = union(int_type, string_type)
        declared = union(int_type, string_type, Tartan::IR::Type::FloatTy.new)
        method_for("union_widen", declared, Tartan::IR::Literal.new(1, inferred))
      end

      private def inter_narrow_fixture : Tartan::IR::Method
        inferred = intersection(int_type, string_type, Tartan::IR::Type::FloatTy.new)
        declared = intersection(int_type, string_type)
        method_for("inter_narrow", declared, Tartan::IR::Literal.new(1, inferred))
      end

      private def inter_elim_union_fixture : Tartan::IR::Method
        inferred = intersection(int_type, string_type)
        declared = union(int_type, string_type)
        method_for("inter_elim_union", declared, Tartan::IR::Literal.new(1, inferred))
      end

      private def nested_union_fixture : Tartan::IR::Method
        inferred = union(union(int_type), string_type)
        declared = union(int_type, string_type)
        method_for("nested_union", declared, Tartan::IR::Literal.new(1, inferred))
      end

      # The premise path: a call the frontend could not resolve becomes a `Prop`
      # parameter, so the emitted theorem is conditional rather than silent.
      private def hypothesis_fixture : Tartan::IR::Method
        hypothesis = Tartan::IR::Hypothesis.new(
          "crystal",
          "String#frobnicate",
          "String#frobnicate -> Tartan.Ty.intTy",
          %(Tartan.CallTyping "String#frobnicate" Tartan.Ty.intTy),
        )
        Tartan::IR::Method.new(
          "assumed",
          [] of Tartan::IR::Parameter,
          int_type,
          Tartan::IR::Literal.new(1),
          nil,
          nil,
          [hypothesis],
        )
      end

      private def method_for(
        name : String,
        return_type : Tartan::IR::Type,
        body : Tartan::IR::Expr,
        params : Array(Tartan::IR::Parameter) = [] of Tartan::IR::Parameter,
      ) : Tartan::IR::Method
        Tartan::IR::Method.new(name, params, return_type, body)
      end

      private def int_type : Tartan::IR::Type
        Tartan::IR::Type::IntTy.new
      end

      private def string_type : Tartan::IR::Type
        Tartan::IR::Type::StringTy.new
      end

      private def union(*members : Tartan::IR::Type) : Tartan::IR::Type
        Tartan::IR::Type::Union.new(members.to_a)
      end

      private def intersection(*members : Tartan::IR::Type) : Tartan::IR::Type
        Tartan::IR::Type::Intersection.new(members.to_a)
      end

      private def nominal(name : String, *args : Tartan::IR::Type) : Tartan::IR::Type
        Tartan::IR::Type::Nominal.new(name, args.to_a)
      end

      private def tuple(*elems : Tartan::IR::Type) : Tartan::IR::Type
        Tartan::IR::Type::Tuple.new(elems.to_a)
      end

      private def proc(params : Array(Tartan::IR::Type), ret : Tartan::IR::Type) : Tartan::IR::Type
        Tartan::IR::Type::Proc.new(params, ret)
      end
    end
  end
end
