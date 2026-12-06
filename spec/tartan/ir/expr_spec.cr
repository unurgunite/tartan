require "../../spec_helper"

describe Tartan::IR::Expr do
  it "infers literal static types" do
    Tartan::IR::Literal.new(nil).static_type.should be_a(Tartan::IR::Type::NilTy)
    Tartan::IR::Literal.new(true).static_type.should be_a(Tartan::IR::Type::BoolTy)
    Tartan::IR::Literal.new(42).static_type.should be_a(Tartan::IR::Type::IntTy)
    Tartan::IR::Literal.new(42_i64).static_type.should be_a(Tartan::IR::Type::IntTy)
    Tartan::IR::Literal.new(4.2).static_type.should be_a(Tartan::IR::Type::FloatTy)
    Tartan::IR::Literal.new("x").static_type.should be_a(Tartan::IR::Type::StringTy)
    Tartan::IR::Literal.new(:x).static_type.should be_a(Tartan::IR::Type::SymbolTy)
  end

  it "keeps an explicit literal type" do
    nominal = Tartan::IR::Type::Nominal.new("Integer", [] of Tartan::IR::Type)
    Tartan::IR::Literal.new(42, nominal).static_type.should eq(nominal)
  end

  it "combines branch purity" do
    int = Tartan::IR::Type::IntTy.new
    call = Tartan::IR::Call.new("load", [] of Tartan::IR::Expr, int, Tartan::IR::Purity::Stateful)
    branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::IsNil,
      Tartan::IR::Var.new("x", Tartan::IR::Type::Union.new([int, Tartan::IR::Type::NilTy.new])),
      Tartan::IR::Return.new(call),
      Tartan::IR::Return.new(Tartan::IR::Literal.new(0)),
    )

    branch.purity.should eq(Tartan::IR::Purity::Stateful)
  end

  it "requires a test type for IsA branches" do
    int = Tartan::IR::Type::IntTy.new
    expect_raises(ArgumentError) do
      Tartan::IR::Branch.new(
        Tartan::IR::Predicate::IsA,
        Tartan::IR::Var.new("x", int),
        Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
        Tartan::IR::Return.new(Tartan::IR::Literal.new(0)),
      )
    end
  end

  it "computes a branch's static type as a union" do
    branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::IsA,
      Tartan::IR::Var.new("x", Tartan::IR::Type::Top.new),
      Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
      Tartan::IR::Return.new(Tartan::IR::Literal.new("x")),
      Tartan::IR::Type::IntTy.new,
    )

    branch.static_type.normalize.should be_a(Tartan::IR::Type::Union)
  end
end
