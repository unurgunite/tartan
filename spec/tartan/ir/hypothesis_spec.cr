require "../../spec_helper"

private def sample_hypothesis(symbol : String = "String#frobnicate") : Tartan::IR::Hypothesis
  Tartan::IR::Hypothesis.new(
    "crystal",
    symbol,
    "#{symbol} -> Tartan.Ty.top",
    %(Tartan.CallTyping #{symbol.inspect} Tartan.Ty.top),
  )
end

describe Tartan::IR::Hypothesis do
  it "builds a stable premise identity" do
    hypothesis = sample_hypothesis

    hypothesis.id.should match(/^hyp:sha256:[0-9a-f]{64}$/)
    hypothesis.id.should eq(sample_hypothesis.id)
  end

  it "changes the identity with the symbol" do
    sample_hypothesis.id.should_not eq(sample_hypothesis("String#other").id)
  end

  it "serializes the semantic fields in a fixed order" do
    hypothesis = sample_hypothesis

    hypothesis.canonical_json.should eq(
      %({"provider":"crystal","symbol":"String#frobnicate",) +
      %("contract":"String#frobnicate -> Tartan.Ty.top",) +
      %("lean_prop":"Tartan.CallTyping \\"String#frobnicate\\" Tartan.Ty.top"}),
    )
  end

  it "rejects an empty field" do
    expect_raises(ArgumentError, /provider/) do
      Tartan::IR::Hypothesis.new("", "s", "c", "p")
    end
    expect_raises(ArgumentError, /proposition/) do
      Tartan::IR::Hypothesis.new("crystal", "s", "c", "")
    end
  end
end

describe Tartan::IR::Method do
  it "reports a method with premises as conditional" do
    int = Tartan::IR::Type::IntTy.new
    plain = Tartan::IR::Method.new("plain", [] of Tartan::IR::Parameter, int, Tartan::IR::Literal.new(1))
    conditional = Tartan::IR::Method.new(
      "conditional",
      [] of Tartan::IR::Parameter,
      int,
      Tartan::IR::Literal.new(1),
      nil,
      nil,
      [sample_hypothesis],
    )

    plain.conditional?.should be_false
    conditional.conditional?.should be_true
    conditional.hypotheses.size.should eq(1)
  end

  it "round-trips premises through canonical JSON" do
    int = Tartan::IR::Type::IntTy.new
    method = Tartan::IR::Method.new(
      "carrier",
      [] of Tartan::IR::Parameter,
      int,
      Tartan::IR::Literal.new(1),
      nil,
      nil,
      [sample_hypothesis],
    )
    restored = Tartan::IR::Serializer.load_method(method.canonical_json)

    restored.hypotheses.size.should eq(1)
    restored.hypotheses.first.id.should eq(method.hypotheses.first.id)
    restored.id.should eq(method.id)
  end
end

describe Tartan::IR::Validator do
  it "reports a duplicate premise" do
    int = Tartan::IR::Type::IntTy.new
    hypothesis = sample_hypothesis
    method = Tartan::IR::Method.new(
      "dup",
      [] of Tartan::IR::Parameter,
      int,
      Tartan::IR::Literal.new(1),
      nil,
      nil,
      [hypothesis, hypothesis],
    )

    errors = Tartan::IR::Validator.new(method).validate
    errors.any?(&.includes?("duplicate hypothesis")).should be_true
  end
end
