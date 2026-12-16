require "../../spec_helper"

private def declarations_json(methods : String, source : String = "rbs") : String
  <<-JSON
    {
      "schema_version": 1,
      "source": "#{source}",
      "source_version": "rbs 4.1.3",
      "methods": [#{methods}]
    }
    JSON
end

private def signature_json(
  method : String,
  return_type : String,
  owner : String? = "Calc",
  class_method : Bool = false,
  params : String = "",
) : String
  owner_json = owner ? owner.inspect : "null"
  <<-JSON
    {"owner": #{owner_json}, "method": #{method.inspect}, "class_method": #{class_method},
     "params": [#{params}], "return_type": #{return_type.inspect}}
    JSON
end

private def load_declarations(methods : String) : Tartan::Contracts::Declarations::Set
  Tartan::Contracts::Declarations.from_json(declarations_json(methods))
end

describe Tartan::Contracts::Declarations do
  it "loads a signature and finds it by owner, name and class-method flag" do
    set = load_declarations(signature_json("label", "Int"))

    signature = set.lookup("Calc", "label", false).as(Tartan::Contracts::Declarations::Signature)
    signature.symbol.should eq("Calc#label")
    signature.return_type.should eq(Tartan::IR::Type::IntTy.new)
    signature.params.should be_empty
    signature.bindable?.should be_true
    set.lookup("Calc", "label", true).should be_nil
    set.lookup("Other", "label", false).should be_nil
  end

  it "spells a singleton method with a dot" do
    set = load_declarations(signature_json("build", "Int", class_method: true))
    set.lookup("Calc", "build", true).as(Tartan::Contracts::Declarations::Signature).symbol.should eq("Calc.build")
  end

  it "reads parameter names, types and kinds" do
    params = %({"name": "value", "type": "String", "kind": "required"})
    set = load_declarations(signature_json("label", "String", params: params))

    signature = set.lookup("Calc", "label", false).as(Tartan::Contracts::Declarations::Signature)
    signature.params.size.should eq(1)
    signature.params.first.name.should eq("value")
    signature.params.first.type.should eq(Tartan::IR::Type::StringTy.new)
    signature.params.first.kind.should eq(Tartan::Contracts::Declarations::Kind::Required)
  end

  it "binds required, optional and keyword parameters" do
    %w[required optional keyword].each do |kind|
      params = %({"name": "value", "type": "String", "kind": "#{kind}"})
      set = load_declarations(signature_json("label", "String", params: params))

      set.lookup("Calc", "label", false).as(Tartan::Contracts::Declarations::Signature).bindable?.should be_true
    end
  end

  it "refuses a signature with a rest, keyword-rest or block parameter" do
    %w[rest keyword_rest block].each do |kind|
      params = %({"name": "value", "type": "String", "kind": "#{kind}"})
      set = load_declarations(signature_json("label", "String", params: params))

      set.lookup("Calc", "label", false).as(Tartan::Contracts::Declarations::Signature).bindable?.should be_false
    end
  end

  it "computes one digest for the same signatures in a different order" do
    first = signature_json("one", "Int")
    second = signature_json("two", "String")
    load_declarations("#{first}, #{second}").digest.should eq(load_declarations("#{second}, #{first}").digest)
  end

  it "rejects an unsupported schema version" do
    json = declarations_json(signature_json("label", "Int")).sub(%("schema_version": 1), %("schema_version": 99))
    expect_raises(Tartan::Contracts::Error, "unsupported declarations schema") do
      Tartan::Contracts::Declarations.from_json(json)
    end
  end

  it "rejects an unknown parameter kind" do
    params = %({"name": "value", "type": "Int", "kind": "splat"})
    expect_raises(Tartan::Contracts::Error, "unknown parameter kind") do
      load_declarations(signature_json("label", "Int", params: params))
    end
  end

  it "rejects malformed JSON" do
    expect_raises(Tartan::Contracts::Error, "cannot parse declarations") do
      Tartan::Contracts::Declarations.from_json("{")
    end
  end
end

describe Tartan::Contracts::TypeParser do
  it "reads the primitives and their aliases" do
    Tartan::Contracts::TypeParser.parse("Int").should eq(Tartan::IR::Type::IntTy.new)
    Tartan::Contracts::TypeParser.parse("bool").should eq(Tartan::IR::Type::BoolTy.new)
    Tartan::Contracts::TypeParser.parse("nil").should eq(Tartan::IR::Type::NilTy.new)
  end

  # RBS and Sorbet spell the primitives `Integer` and `Boolean`, and a name the
  # language does not know silently becomes a nominal type nobody's body can
  # satisfy.  A producer of either document should not have to rename them.
  it "reads the spellings a foreign document uses" do
    Tartan::Contracts::TypeParser.parse("Integer").should eq(Tartan::IR::Type::IntTy.new)
    Tartan::Contracts::TypeParser.parse("Boolean").should eq(Tartan::IR::Type::BoolTy.new)
  end

  it "makes a nilable type a union with nil" do
    Tartan::Contracts::TypeParser.parse("String?").should eq(
      Tartan::IR::Type::Union.new([Tartan::IR::Type::StringTy.new, Tartan::IR::Type::NilTy.new]).normalize
    )
  end

  it "leaves a generic type out of the nilable rewrite" do
    Tartan::Contracts::TypeParser.parse("Array(Int)").to_lean.should eq("Tartan.Ty.nominal \"Array\" [Tartan.Ty.intTy]")
  end

  it "reads every argument of a generic type" do
    Tartan::Contracts::TypeParser.parse("Hash(Symbol, Integer)").to_lean.should eq(
      "Tartan.Ty.nominal \"Hash\" [Tartan.Ty.symbolTy, Tartan.Ty.intTy]"
    )
  end

  it "reads a tuple" do
    Tartan::Contracts::TypeParser.parse("Tuple(Int, String)").to_lean.should eq(
      "Tartan.Ty.tuple [Tartan.Ty.intTy, Tartan.Ty.stringTy]"
    )
  end

  it "keeps a union member nilable" do
    Tartan::Contracts::TypeParser.parse("Int|String?").to_lean.should eq(
      "Tartan.Ty.union [Tartan.Ty.intTy, Tartan.Ty.nilTy, Tartan.Ty.stringTy]"
    )
  end

  it "treats the names that promise nothing as top" do
    %w[untyped void].each do |name|
      Tartan::Contracts::TypeParser.parse(name).should eq(Tartan::IR::Type::Top.new)
    end
  end

  it "keeps self as a marker the frontend resolves" do
    Tartan::Contracts::TypeParser.parse("self").should be_a(Tartan::IR::Type::SelfTy)
  end

  it "makes an unknown name a nominal type" do
    Tartan::Contracts::TypeParser.parse("Integr").should be_a(Tartan::IR::Type::Nominal)
  end
end
