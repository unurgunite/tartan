require "../../spec_helper"

private def with_decl_env(name : String, value : String?, &)
  original = ENV[name]?
  if value
    ENV[name] = value
  else
    ENV.delete(name)
  end
  yield
ensure
  if original
    ENV[name] = original
  else
    ENV.delete(name)
  end
end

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

  it "rejects a document larger than the import byte limit" do
    with_decl_env("TARTAN_MAX_IMPORT_BYTES", "32") do
      expect_raises(Tartan::Contracts::Error, /limit is 32/) do
        load_declarations(signature_json("label", "Int"))
      end
    end
  end

  it "rejects more methods than the import entry limit" do
    with_decl_env("TARTAN_MAX_IMPORT_ENTRIES", "1") do
      methods = "#{signature_json("one", "Int")}, #{signature_json("two", "Int")}"
      expect_raises(Tartan::Contracts::Error, /has 2 methods, limit is 1/) do
        load_declarations(methods)
      end
    end
  end

  it "deduplicates identical declarations and rejects conflicting ones" do
    signature = signature_json("label", "Int")
    set = load_declarations("#{signature}, #{signature}")
    set.size.should eq(1)

    conflict = signature_json("label", "String")
    expect_raises(Tartan::Contracts::Error, /conflicting declaration for Calc#label/) do
      load_declarations("#{signature}, #{conflict}")
    end
  end

  it "finds an Object signature for a top-level source method" do
    set = load_declarations(signature_json("label", "Int", owner: "Object"))
    set.lookup(nil, "label", false).should_not be_nil
  end

  it "rejects empty names and types" do
    expect_raises(Tartan::Contracts::Error, /method must not be empty/) do
      load_declarations(signature_json("", "Int"))
    end
    expect_raises(Tartan::Contracts::Error, /empty return type/) do
      load_declarations(signature_json("label", ""))
    end
    expect_raises(Tartan::Contracts::Error, /empty parameter type/) do
      params = %({"name": "value", "type": "", "kind": "required"})
      load_declarations(signature_json("label", "Int", params: params))
    end
  end

  it "rejects repeated parameter names" do
    params = %({"name": "value", "type": "Int", "kind": "required"}, {"name": "value", "type": "Int", "kind": "required"})
    expect_raises(Tartan::Contracts::Error, /repeats parameter "value"/) do
      load_declarations(signature_json("label", "Int", params: params))
    end
  end

  it "rejects deeply nested type text" do
    with_decl_env("TARTAN_MAX_TYPE_DEPTH", "2") do
      expect_raises(Tartan::Contracts::Error, /type nesting exceeds 2 levels/) do
        load_declarations(signature_json("label", "Array(Array(Array(Int)))"))
      end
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

  it "rejects malformed type text" do
    [
      "", "   ", "Integer |", "| Integer", "Integer | | String", "Array(", "Integer)",
      "(Integer)", "Array()", "Array(Integer,)", "Tuple(Int,)", "Foo(Bar)(Baz)",
    ].each do |text|
      expect_raises(Tartan::Contracts::Error) do
        Tartan::Contracts::TypeParser.parse(text)
      end
    end
  end
end
