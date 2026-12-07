require "../../../spec_helper"

private def int_type
  Tartan::IR::Type::IntTy.new
end

private def identity_method(name : String, type : Tartan::IR::Type) : Tartan::IR::Method
  Tartan::IR::Method.new(
    name,
    [Tartan::IR::Parameter.new("x", type)],
    type,
    Tartan::IR::Return.new(Tartan::IR::Var.new("x", type)),
  )
end

describe Tartan::Backends::Lean4::Emitter do
  it "emits a definition and a reflexivity theorem" do
    emitter = Tartan::Backends::Lean4::Emitter.new
    lean = emitter.emit(identity_method("identity", int_type))

    lean.should contain("def identity (_x : Tartan.Ty) : Tartan.Ty :=")
    lean.should contain("Tartan.Ty.intTy")
    lean.should contain("theorem identity_sound (x : Tartan.Ty) :")
    lean.should contain("Tartan.Subtype (identity x) (Tartan.Ty.intTy)")
    lean.should contain("exact Tartan.subtype_refl _")
  end

  it "uses the top rule for a declared top return type" do
    method = Tartan::IR::Method.new(
      "name",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::Top.new,
      Tartan::IR::Literal.new("tartan"),
    )

    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)
    lean.should contain("exact Tartan.subtype_top _")
  end

  it "emits a union elimination proof when the source union fits the target" do
    inferred = Tartan::IR::Type::Union.new([int_type, Tartan::IR::Type::StringTy.new])
    declared = Tartan::IR::Type::Union.new([
      int_type,
      Tartan::IR::Type::StringTy.new,
      Tartan::IR::Type::BoolTy.new,
    ])
    method = Tartan::IR::Method.new(
      "widen",
      [] of Tartan::IR::Parameter,
      declared,
      Tartan::IR::Literal.new(1, inferred),
    )

    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)
    lean.should contain("apply Tartan.Subtype.union_elim")
    lean.should contain("rcases hm with rfl | rfl")
  end

  it "rejects return types it cannot prove" do
    method = Tartan::IR::Method.new(
      "mismatch",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::StringTy.new,
      Tartan::IR::Literal.new(1),
    )

    expect_raises(Tartan::Backends::Lean4::Emitter::UnsupportedSubtyping) do
      Tartan::Backends::Lean4::Emitter.new.emit(method)
    end
  end
end
