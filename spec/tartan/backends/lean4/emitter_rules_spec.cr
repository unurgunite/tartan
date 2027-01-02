require "../../../spec_helper"

private def rules_int : Tartan::IR::Type
  Tartan::IR::Type::IntTy.new
end

private def rules_string : Tartan::IR::Type
  Tartan::IR::Type::StringTy.new
end

private def emit_rules(method : Tartan::IR::Method) : String
  Tartan::Backends::Lean4::Emitter.new.emit(method)
end

private def no_params(return_type : Tartan::IR::Type, body : Tartan::IR::Expr) : Tartan::IR::Method
  Tartan::IR::Method.new("rules", [] of Tartan::IR::Parameter, return_type, body)
end

private def named_rules(name : String, return_type : Tartan::IR::Type, body : Tartan::IR::Expr) : Tartan::IR::Method
  Tartan::IR::Method.new(name, [] of Tartan::IR::Parameter, return_type, body)
end

describe Tartan::Backends::Lean4::Emitter do
  it "emits the bottom rule when the inferred type is bot" do
    lean = emit_rules(no_params(rules_int, Tartan::IR::Raise.new(Tartan::IR::Literal.new("boom"))))
    lean.should contain("exact Tartan.subtype_bot _")
  end

  it "emits a union membership proof" do
    declared = Tartan::IR::Type::Union.new([rules_int, rules_string])
    lean = emit_rules(no_params(declared, Tartan::IR::Literal.new(1)))

    lean.should contain("exact Tartan.Subtype.union_sup (by simp [rules])")
  end

  it "emits an intersection projection proof" do
    inferred = Tartan::IR::Type::Intersection.new([rules_int, rules_string])
    lean = emit_rules(no_params(rules_int, Tartan::IR::Literal.new(1, inferred)))

    lean.should contain("exact Tartan.Subtype.inter_elim (by simp)")
  end

  it "emits an intersection introduction proof" do
    inferred = Tartan::IR::Type::Intersection.new([rules_int, rules_string, Tartan::IR::Type::FloatTy.new])
    declared = Tartan::IR::Type::Intersection.new([rules_int, rules_string])
    lean = emit_rules(no_params(declared, Tartan::IR::Literal.new(1, inferred)))

    lean.should contain("apply Tartan.Subtype.inter_intro")
    lean.should contain("exact Tartan.Subtype.inter_elim (by simp)")
  end

  it "emits a nominal argument proof" do
    inferred = Tartan::IR::Type::Nominal.new("Array", [rules_int])
    declared = Tartan::IR::Type::Nominal.new("Array", [Tartan::IR::Type::Top.new])
    lean = emit_rules(no_params(declared, Tartan::IR::Literal.new(1, inferred)))

    lean.should contain(
      "exact Tartan.Subtype.nominal ((Tartan.SubtypeList.cons (Tartan.subtype_top _) Tartan.SubtypeList.nil))"
    )
  end

  it "emits a tuple element proof" do
    inferred = Tartan::IR::Type::Tuple.new([rules_int])
    declared = Tartan::IR::Type::Tuple.new([Tartan::IR::Type::Top.new])
    lean = emit_rules(no_params(declared, Tartan::IR::Literal.new(1, inferred)))

    lean.should contain(
      "exact Tartan.Subtype.tuple ((Tartan.SubtypeList.cons (Tartan.subtype_top _) Tartan.SubtypeList.nil))"
    )
  end

  it "emits a proc proof with contravariant parameters" do
    inferred = Tartan::IR::Type::Proc.new([Tartan::IR::Type::Top.new], rules_int)
    declared = Tartan::IR::Type::Proc.new([rules_int], Tartan::IR::Type::Top.new)
    lean = emit_rules(no_params(declared, Tartan::IR::Literal.new(1, inferred)))

    lean.should contain(
      "exact Tartan.Subtype.proc ((Tartan.SubtypeList.cons (Tartan.subtype_top _) Tartan.SubtypeList.nil)) (Tartan.subtype_top _)"
    )
  end

  it "sanitizes Lean identifiers" do
    {"def" => "def _def ", "1x" => "def _1x ", "foo?" => "def foo_ "}.each do |name, expected|
      lean = emit_rules(named_rules(name, rules_int, Tartan::IR::Literal.new(1)))
      lean.should contain(expected)
    end
  end

  it "chains a union widening through the intersection projection" do
    inferred = Tartan::IR::Type::Intersection.new([rules_int, rules_string])
    declared = Tartan::IR::Type::Union.new([rules_int, rules_string])
    lean = emit_rules(no_params(declared, Tartan::IR::Literal.new(1, inferred)))

    lean.should contain("Tartan.Subtype.trans")
    lean.should contain("Tartan.Subtype.inter_elim")
    lean.should contain("Tartan.Subtype.union_sup")
  end

  # The emitter states only that it has no rule.  Whether that is a false
  # obligation or a limit is the caller's call, so the message does not say.
  it "rejects a pair with no rule" do
    expect_raises(Tartan::Backends::Lean4::Emitter::UnsupportedSubtyping, /cannot emit a proof/) do
      emit_rules(no_params(rules_string, Tartan::IR::Literal.new(1)))
    end
  end

  it "rejects a nominal type with a different name" do
    inferred = Tartan::IR::Type::Nominal.new("Array", [rules_int])
    declared = Tartan::IR::Type::Nominal.new("Hash", [rules_int])

    expect_raises(Tartan::Backends::Lean4::Emitter::UnsupportedSubtyping) do
      emit_rules(no_params(declared, Tartan::IR::Literal.new(1, inferred)))
    end
  end

  it "rejects procedures of different arity" do
    inferred = Tartan::IR::Type::Proc.new([] of Tartan::IR::Type, rules_int)
    declared = Tartan::IR::Type::Proc.new([rules_int], Tartan::IR::Type::Top.new)

    expect_raises(Tartan::Backends::Lean4::Emitter::UnsupportedSubtyping, /cannot emit a proof/) do
      emit_rules(no_params(declared, Tartan::IR::Literal.new(1, inferred)))
    end
  end

  it "rejects tuple elements of different arity" do
    inferred = Tartan::IR::Type::Tuple.new([rules_int])
    declared = Tartan::IR::Type::Tuple.new([rules_int, rules_string])

    expect_raises(Tartan::Backends::Lean4::Emitter::UnsupportedSubtyping, /cannot emit a proof/) do
      emit_rules(no_params(declared, Tartan::IR::Literal.new(1, inferred)))
    end
  end

  it "uses a custom namespace" do
    lean = Tartan::Backends::Lean4::Emitter.new("Tartan.Custom").emit(
      no_params(rules_int, Tartan::IR::Literal.new(1))
    )

    lean.should contain("namespace Tartan.Custom")
    lean.should contain("end Tartan.Custom")
  end
end
