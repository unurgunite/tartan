require "../../spec_helper"

private def property_types : Array(Tartan::IR::Type)
  int = Tartan::IR::Type::IntTy.new
  string = Tartan::IR::Type::StringTy.new
  [
    Tartan::IR::Type::Bot.new,
    Tartan::IR::Type::Top.new,
    Tartan::IR::Type::NilTy.new,
    Tartan::IR::Type::BoolTy.new,
    int,
    Tartan::IR::Type::FloatTy.new,
    string,
    Tartan::IR::Type::SymbolTy.new,
    Tartan::IR::Type::Nominal.new("Array", [int]),
    Tartan::IR::Type::Union.new([string, int, Tartan::IR::Type::Bot.new]),
    Tartan::IR::Type::Intersection.new([string, int, Tartan::IR::Type::Top.new]),
    Tartan::IR::Type::Tuple.new([int, string]),
    Tartan::IR::Type::Proc.new([int], string),
  ]
end

describe Tartan::IR::Type do
  it "is idempotent for representative types" do
    property_types.each do |type|
      once = type.normalize
      once.normalize.should eq(once)
    end
  end

  it "normalizes unions and intersections independently of member order" do
    types = property_types
    types.each do |left|
      types.each do |right|
        union(left, right).should eq(union(right, left))
        intersection(left, right).should eq(intersection(right, left))
      end
    end
  end

  it "keeps normalized compounds sorted and unique" do
    [
      Tartan::IR::Type::Union.new([string_type, int_type, int_type, Tartan::IR::Type::Bot.new]),
      Tartan::IR::Type::Intersection.new([string_type, int_type, int_type, Tartan::IR::Type::Top.new]),
    ].each do |type|
      normalized = type.normalize
      members = compound_members(normalized)
      keys = members.map(&.lean_key)
      keys.each_cons(2).all? { |(left, right)| left <= right }.should be_true
      members.uniq.size.should eq(members.size)
    end
  end

  it "orders union members by the Lean canonical key" do
    union = Tartan::IR::Type::Union.new([
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Type::NilTy.new,
      Tartan::IR::Type::BoolTy.new,
    ]).normalize

    union.as(Tartan::IR::Type::Union).members.map(&.to_lean).should eq([
      "Tartan.Ty.nilTy",
      "Tartan.Ty.boolTy",
      "Tartan.Ty.intTy",
    ])
  end

  it "orders composite members by the same key as Lean" do
    union = Tartan::IR::Type::Union.new([
      Tartan::IR::Type::Proc.new([int_type], string_type),
      Tartan::IR::Type::Tuple.new([int_type]),
      Tartan::IR::Type::Nominal.new("Array", [int_type]),
      Tartan::IR::Type::Intersection.new([int_type, string_type]),
    ]).normalize

    union.as(Tartan::IR::Type::Union).members.map(&.to_lean).should eq([
      %(Tartan.Ty.nominal "Array" [Tartan.Ty.intTy]),
      "Tartan.Ty.inter [Tartan.Ty.intTy, Tartan.Ty.stringTy]",
      "Tartan.Ty.tuple [Tartan.Ty.intTy]",
      "Tartan.Ty.proc [Tartan.Ty.intTy] (Tartan.Ty.stringTy)",
    ])
  end

  it "drops bot from unions and top from intersections" do
    union_members = compound_members(
      Tartan::IR::Type::Union.new([int_type, string_type, Tartan::IR::Type::Bot.new]).normalize
    )
    inter_members = compound_members(
      Tartan::IR::Type::Intersection.new([int_type, string_type, Tartan::IR::Type::Top.new]).normalize
    )

    union_members.any?(Tartan::IR::Type::Bot).should be_false
    inter_members.any?(Tartan::IR::Type::Top).should be_false
  end

  it "compares types structurally" do
    first = Tartan::IR::Type::Nominal.new("Array", [int_type])
    second = Tartan::IR::Type::Nominal.new("Array", [int_type])
    other = Tartan::IR::Type::Nominal.new("Array", [string_type])

    first.should eq(second)
    first.should_not eq(other)
  end

  it "escapes control characters in Lean string literals" do
    Tartan::IR::Type.lean_string("a\nb\tc").should eq("\"a\\nb\\tc\"")
  end
end

private def int_type : Tartan::IR::Type
  Tartan::IR::Type::IntTy.new
end

private def string_type : Tartan::IR::Type
  Tartan::IR::Type::StringTy.new
end

private def union(left : Tartan::IR::Type, right : Tartan::IR::Type) : Tartan::IR::Type
  Tartan::IR::Type::Union.new([left, right]).normalize
end

private def intersection(left : Tartan::IR::Type, right : Tartan::IR::Type) : Tartan::IR::Type
  Tartan::IR::Type::Intersection.new([left, right]).normalize
end

private def compound_members(type : Tartan::IR::Type) : Array(Tartan::IR::Type)
  case type
  when Tartan::IR::Type::Union
    type.members
  when Tartan::IR::Type::Intersection
    type.members
  else
    raise "expected a compound type, got #{type.class}"
  end
end
