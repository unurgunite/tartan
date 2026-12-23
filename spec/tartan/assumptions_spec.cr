require "../spec_helper"

describe "assumption reporting" do
  it "lists declared parameters, inferred ivars and contracts" do
    result = Tartan::Frontends.translate(<<-CR, "assume.cr")
      class Counter
        @value : Int32

        def bump(step : Int32) : Int32
          @value = step
          @value + 1
        end
      end
      CR

    method = result.methods.find!(&.name.==("bump"))
    assumptions = Tartan::Diagnostics::Verifier.assumptions_for(method)
    sources = assumptions.map(&.source)
    sources.should contain("annotation")
    sources.should contain("inference")
    sources.should contain("contract")
    assumptions.any?(&.reference.includes?("Counter#bump param step")).should be_true
    assumptions.any?(&.reference.includes?("ivar @value")).should be_true
    assumptions.any?(&.reference.includes?("Int#+/1")).should be_true
  end

  it "serializes assumptions in the report and its text" do
    report = Tartan::Diagnostics::Report.new([] of Tartan::Diagnostics::Diagnostic)
    report = report.with_assumptions([Tartan::Diagnostics::Assumption.new("hypothesis", "hyp:sha256:abc")])
    json = JSON.parse(report.to_json)
    json["version"].should eq(3)
    json["assumptions"].as_a.size.should eq(1)
    report.to_text.should contain("assuming: hypothesis hyp:sha256:abc")
  end

  it "refuses empty assumption fields" do
    expect_raises(ArgumentError) do
      Tartan::Diagnostics::Assumption.new("", "reference")
    end
  end
end
