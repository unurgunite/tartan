require "../spec_helper"

private def permutation_types : Array(Tartan::IR::Type)
  int = Tartan::IR::Type::IntTy.new
  string = Tartan::IR::Type::StringTy.new
  [
    int,
    string,
    Tartan::IR::Type::Nominal.new("Array", [Tartan::IR::Type::Union.new([string, int])]),
    Tartan::IR::Type::Union.new([Tartan::IR::Type::BoolTy.new, int]),
    Tartan::IR::Type::Intersection.new([Tartan::IR::Type::SymbolTy.new, Tartan::IR::Type::Top.new]),
    Tartan::IR::Type::Tuple.new([int, string]),
  ]
end

private def union_method(members : Array(Tartan::IR::Type)) : Tartan::IR::Method
  type = Tartan::IR::Type::Union.new(members).normalize
  Tartan::IR::Method.new("pick", [] of Tartan::IR::Parameter, type, Tartan::IR::Literal.new(1))
end

describe "determinism" do
  it "normalizes every permutation of a union to the same canonical type" do
    members = permutation_types
    baseline = Tartan::IR::Type::Union.new(members).normalize.to_lean
    members.permutations.each do |order|
      normalized = Tartan::IR::Type::Union.new(order).normalize
      normalized.to_lean.should eq(baseline)
      normalized.normalize.to_lean.should eq(baseline)
    end
  end

  it "normalizes every permutation of an intersection to the same canonical type" do
    members = permutation_types
    baseline = Tartan::IR::Type::Intersection.new(members).normalize.to_lean
    members.permutations.each do |order|
      normalized = Tartan::IR::Type::Intersection.new(order).normalize
      normalized.to_lean.should eq(baseline)
      normalized.normalize.to_lean.should eq(baseline)
    end
  end

  it "gives equal union orderings the same method id, JSON and Lean module" do
    members = permutation_types
    emitter = Tartan::Backends::Lean4::Emitter.new
    first = union_method(members)
    second = union_method(members.reverse)

    first.id.should eq(second.id)
    first.canonical_json.should eq(second.canonical_json)
    emitter.emit(first).should eq(emitter.emit(second))
  end

  it "emits byte-identical batch modules for the same method list" do
    methods = [union_method(permutation_types), union_method(permutation_types.reverse)]
    first = Tartan::Backends::Lean4::BatchEmitter.new(methods).source
    second = Tartan::Backends::Lean4::BatchEmitter.new(methods).source

    first.should eq(second)
  end

  it "translates a Ruby source to identical IR on repeated runs" do
    source = "class Bag\n  def first(list)\n    list[0]\n  end\nend"
    first = Tartan::Frontends::Ruby::Frontend.translate(source, "bag.rb")
    second = Tartan::Frontends::Ruby::Frontend.translate(source, "bag.rb")

    first.methods.map(&.canonical_json).should eq(second.methods.map(&.canonical_json))
    first.methods.map(&.id).should eq(second.methods.map(&.id))
  end

  it "keeps hypothesis ids independent of construction order" do
    first = Tartan::IR::Hypothesis.new("ruby", "String#to_s", "String#to_s -> String", "Tartan.CallTyping \"String#to_s\" Tartan.Ty.stringTy")
    second = Tartan::IR::Hypothesis.new("ruby", "String#to_s", "String#to_s -> String", "Tartan.CallTyping \"String#to_s\" Tartan.Ty.stringTy")

    first.id.should eq(second.id)
  end
end
