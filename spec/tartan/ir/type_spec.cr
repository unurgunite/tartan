require "../../spec_helper"

describe Tartan::IR::Type do
  it "flattens, strips bot, sorts, and deduplicates unions" do
    int = Tartan::IR::Type::IntTy.new
    string = Tartan::IR::Type::StringTy.new
    union = Tartan::IR::Type::Union.new([
      int,
      Tartan::IR::Type::Bot.new,
      Tartan::IR::Type::Union.new([string, int]),
    ])

    normalized = union.normalize
    normalized.should be_a(Tartan::IR::Type::Union)
    normalized.as(Tartan::IR::Type::Union).members.map(&.to_lean).should eq([
      "Tartan.Ty.intTy",
      "Tartan.Ty.stringTy",
    ])
  end

  it "collapses a union containing top" do
    union = Tartan::IR::Type::Union.new([
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Type::Top.new,
      Tartan::IR::Type::StringTy.new,
    ])

    union.normalize.should be_a(Tartan::IR::Type::Top)
  end

  it "collapses an empty union to bot and an empty intersection to top" do
    Tartan::IR::Type::Union.new.normalize.should be_a(Tartan::IR::Type::Bot)
    Tartan::IR::Type::Intersection.new.normalize.should be_a(Tartan::IR::Type::Top)
  end

  it "collapses singleton unions and intersections" do
    Tartan::IR::Type::Union.new([Tartan::IR::Type::IntTy.new]).normalize
      .should be_a(Tartan::IR::Type::IntTy)
    Tartan::IR::Type::Intersection.new([Tartan::IR::Type::IntTy.new]).normalize
      .should be_a(Tartan::IR::Type::IntTy)
  end

  it "normalizes intersections dually" do
    int = Tartan::IR::Type::IntTy.new
    string = Tartan::IR::Type::StringTy.new
    inter = Tartan::IR::Type::Intersection.new([
      int,
      Tartan::IR::Type::Top.new,
      Tartan::IR::Type::Intersection.new([string, int]),
    ])

    normalized = inter.normalize
    normalized.should be_a(Tartan::IR::Type::Intersection)
    normalized.as(Tartan::IR::Type::Intersection).members.map(&.to_lean).should eq([
      "Tartan.Ty.intTy",
      "Tartan.Ty.stringTy",
    ])
  end

  it "normalizes nominal arguments, tuples, and procs recursively" do
    int = Tartan::IR::Type::IntTy.new
    string = Tartan::IR::Type::StringTy.new
    nominal = Tartan::IR::Type::Nominal.new("Array", [
      Tartan::IR::Type::Union.new([int, Tartan::IR::Type::Bot.new]),
    ])
    proc = Tartan::IR::Type::Proc.new(
      [Tartan::IR::Type::Union.new([string, string])],
      Tartan::IR::Type::Tuple.new([int, Tartan::IR::Type::Union.new([int])]),
    )

    nominal.normalize.should eq(Tartan::IR::Type::Nominal.new("Array", [int]))
    proc.normalize.should eq(
      Tartan::IR::Type::Proc.new([string], Tartan::IR::Type::Tuple.new([int, int]))
    )
  end

  it "escapes nominal names for Lean string literals" do
    type = Tartan::IR::Type::Nominal.new("A\"B\\C", [] of Tartan::IR::Type)
    type.to_lean.should eq("Tartan.Ty.nominal \"A\\\"B\\\\C\" []")
  end

  it "serializes every constructor to Lean syntax" do
    int = Tartan::IR::Type::IntTy.new
    Tartan::IR::Type::Bot.new.to_lean.should eq("Tartan.Ty.bot")
    Tartan::IR::Type::Top.new.to_lean.should eq("Tartan.Ty.top")
    Tartan::IR::Type::NilTy.new.to_lean.should eq("Tartan.Ty.nilTy")
    Tartan::IR::Type::BoolTy.new.to_lean.should eq("Tartan.Ty.boolTy")
    int.to_lean.should eq("Tartan.Ty.intTy")
    Tartan::IR::Type::FloatTy.new.to_lean.should eq("Tartan.Ty.floatTy")
    Tartan::IR::Type::StringTy.new.to_lean.should eq("Tartan.Ty.stringTy")
    Tartan::IR::Type::SymbolTy.new.to_lean.should eq("Tartan.Ty.symbolTy")
    Tartan::IR::Type::Tuple.new([int]).to_lean.should eq("Tartan.Ty.tuple [Tartan.Ty.intTy]")
    Tartan::IR::Type::Proc.new([int], int).to_lean
      .should eq("Tartan.Ty.proc [Tartan.Ty.intTy] (Tartan.Ty.intTy)")
  end
end
