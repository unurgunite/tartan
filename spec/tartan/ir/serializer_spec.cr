require "../../spec_helper"

describe Tartan::IR::Serializer do
  it "round-trips every expression node through canonical JSON" do
    int = Tartan::IR::Type::IntTy.new
    span = Tartan::IR::SourceSpan.new("sample.cr", 1, 1, 1, 8)
    exprs = [
      Tartan::IR::Literal.new(1).with_span(span),
      Tartan::IR::Literal.new(nil),
      Tartan::IR::Literal.new(:to_s),
      Tartan::IR::Var.new("x", int),
      Tartan::IR::Assign.new("x", Tartan::IR::Literal.new(1)),
      Tartan::IR::Branch.new(
        Tartan::IR::Predicate::IsNil,
        Tartan::IR::Var.new("x", Tartan::IR::Type::Top.new),
        Tartan::IR::Return.new(Tartan::IR::Literal.new(nil)),
        Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
      ),
      Tartan::IR::Call.new("load", [Tartan::IR::Literal.new(1)], int),
      Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
      Tartan::IR::Phi.new("merged", [Tartan::IR::Literal.new(1), Tartan::IR::Literal.new(2)]),
      Tartan::IR::EqLiteral.new(Tartan::IR::Var.new("x", int), 1),
      Tartan::IR::RespondsTo.new(Tartan::IR::Var.new("x", int), "to_s"),
      Tartan::IR::IvarRead.new("@value", int),
      Tartan::IR::IvarWrite.new("@value", Tartan::IR::Literal.new(1)),
      Tartan::IR::GlobalRead.new("$value", int),
      Tartan::IR::GlobalWrite.new("$value", Tartan::IR::Literal.new(1)),
      Tartan::IR::ConstantRead.new("MAX_SIZE", int),
      Tartan::IR::Raise.new(Tartan::IR::Literal.new("boom")),
      Tartan::IR::Rescue.new(
        Tartan::IR::Literal.new(1),
        Tartan::IR::Literal.new("fallback"),
        Tartan::IR::Type::Top.new,
        "error",
      ),
      Tartan::IR::Loop.new(
        Tartan::IR::Literal.new(true),
        Tartan::IR::IvarWrite.new("@value", Tartan::IR::Literal.new(1)),
      ),
    ]

    exprs.each do |expr|
      method = Tartan::IR::Method.new(
        "sample",
        [] of Tartan::IR::Parameter,
        expr.static_type,
        Tartan::IR::Return.new(expr),
      )
      json = method.canonical_json
      loaded = Tartan::IR::Serializer.load_method(json)

      Tartan::IR::Serializer.dump_method(loaded).should eq(json)
      loaded.id.should eq(method.id)
    end
  end

  it "carries the owner and the class-method flag through the payload" do
    method = Tartan::IR::Method.new(
      "label",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::StringTy.new,
      Tartan::IR::Return.new(Tartan::IR::Literal.new("a")),
      owner: "Outer::A",
      class_method: true,
    )

    json = Tartan::IR::Serializer.dump_method(method)
    loaded = Tartan::IR::Serializer.load_method(json)

    loaded.owner.should eq("Outer::A")
    loaded.class_method?.should be_true
    loaded.symbol.should eq("Outer::A.label")
    Tartan::IR::Serializer.dump_method(loaded).should eq(json)
  end

  it "keeps two same-named methods apart by their owner" do
    instance = Tartan::IR::Method.new(
      "label",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::StringTy.new,
      Tartan::IR::Return.new(Tartan::IR::Literal.new("a")),
      owner: "A",
    )
    other = Tartan::IR::Method.new(
      "label",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::StringTy.new,
      Tartan::IR::Return.new(Tartan::IR::Literal.new("b")),
      owner: "B",
    )

    instance.symbol.should eq("A#label")
    other.symbol.should eq("B#label")
    instance.symbol.should_not eq(other.symbol)
  end

  it "produces deterministic method ids" do
    method = Tartan::IR::Method.new(
      "sample",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
    )
    same = Tartan::IR::Method.new(
      "sample",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
    )
    other = Tartan::IR::Method.new(
      "sample",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Return.new(Tartan::IR::Literal.new(2)),
    )

    method.id.should eq(same.id)
    method.id.should_not eq(other.id)
  end

  it "rejects a payload whose id does not match" do
    method = Tartan::IR::Method.new(
      "sample",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
    )
    json = method.canonical_json.sub(method.id, "0" * 64)

    expect_raises(ArgumentError) do
      Tartan::IR::Serializer.load_method(json)
    end
  end

  it "writes canonical JSON with a fixed field order" do
    method = Tartan::IR::Method.new(
      "id",
      [Tartan::IR::Parameter.new("x", Tartan::IR::Type::IntTy.new)],
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Return.new(Tartan::IR::Var.new("x", Tartan::IR::Type::IntTy.new)),
    )
    json = method.canonical_json

    json.should start_with(%({"name":"id","id":"#{method.id}","params":))
    json.should contain(%("return_type":{"kind":"int"}))
    json.should contain(%("body":{"kind":"return","value":))
    json.should contain(%("purity":"pure"))
    json.should contain(%("hypotheses":[]))
    json.should_not contain(" ")
  end

  it "changes the method id when the signature or body changes" do
    int = Tartan::IR::Type::IntTy.new
    base = Tartan::IR::Method.new(
      "sample",
      [Tartan::IR::Parameter.new("x", int)],
      int,
      Tartan::IR::Return.new(Tartan::IR::Var.new("x", int)),
    )
    variants = [
      Tartan::IR::Method.new(
        "sample",
        [Tartan::IR::Parameter.new("y", int)],
        int,
        Tartan::IR::Return.new(Tartan::IR::Var.new("x", int)),
      ),
      Tartan::IR::Method.new(
        "sample",
        [Tartan::IR::Parameter.new("x", int)],
        Tartan::IR::Type::StringTy.new,
        Tartan::IR::Return.new(Tartan::IR::Var.new("x", int)),
      ),
      Tartan::IR::Method.new(
        "sample",
        [Tartan::IR::Parameter.new("x", int)],
        int,
        Tartan::IR::Return.new(Tartan::IR::Literal.new(2)),
      ),
    ]

    variants.each(&.id.should_not(eq(base.id)))
  end

  it "loads a payload without an id" do
    int = Tartan::IR::Type::IntTy.new
    method = Tartan::IR::Method.new(
      "sample",
      [] of Tartan::IR::Parameter,
      int,
      Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
    )
    payload = method.canonical_json.sub(/"id":"[0-9a-f]{64}",/, "")

    loaded = Tartan::IR::Serializer.load_method(payload)
    loaded.id.should eq(method.id)
  end

  it "rejects unknown type and expression kinds" do
    base = %({"name":"sample","params":[],"return_type":{"kind":"int"},"body":{"kind":"return","value":{"kind":"literal","value":{"kind":"int","value":1}}},"purity":"pure"})

    expect_raises(ArgumentError) do
      Tartan::IR::Serializer.load_method(base.sub(%({"kind":"int"}), %({"kind":"bogus"})))
    end
    expect_raises(ArgumentError) do
      Tartan::IR::Serializer.load_method(base.sub(%("kind":"return"), %("kind":"bogus")))
    end
  end

  it "rejects missing fields and malformed JSON" do
    missing_body = %({"name":"sample","params":[],"return_type":{"kind":"int"},"purity":"pure"})

    expect_raises(ArgumentError) do
      Tartan::IR::Serializer.load_method(missing_body)
    end
    expect_raises(JSON::ParseException) do
      Tartan::IR::Serializer.load_method("{")
    end
  end
end
