require "../spec_helper"

private def assumptions_method(source : String, file : String) : Tartan::IR::Method
  result = Tartan::Frontends.translate(source, file)
  result.methods.first
end

describe Tartan::Diagnostics::Assumption do
  it "records annotations and contracts while translating" do
    method = assumptions_method("class Calc\n  def add(a : Int32, b : Int32) : Int32\n    a + b\n  end\nend\n", "calc.cr")
    references = method.assumptions.map { |assumption| "#{assumption.source}:#{assumption.reference}" }

    references.should contain("annotation:Calc#add param a")
    references.should contain("annotation:Calc#add param b")
    references.should contain("contract:Int#+/1")
  end

  it "records nothing for a method with no parameters or calls" do
    method = assumptions_method("def seven : Int32\n  7\nend\n", "seven.cr")

    Tartan::Diagnostics::Verifier.assumptions_for(method).should be_empty
  end

  it "serializes and prints assumptions on a report" do
    report = Tartan::Diagnostics::Report.new(
      assumptions: [Tartan::Diagnostics::Assumption.new("annotation", "Calc#add param a")],
    )

    report.to_json.should contain(%q("assumptions":[{"source":"annotation","reference":"Calc#add param a"}]))
    report.to_text.should contain("  assuming: annotation Calc#add param a")
  end
end
