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
end
