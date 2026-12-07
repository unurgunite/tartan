require "../../spec_helper"

private def diagnostic_report : Tartan::Diagnostics::Report
  diagnostic = Tartan::Diagnostics::Diagnostic.new(
    "lean.unsolved_goals",
    "error",
    "unsolved goals",
    "src/example.cr",
    10,
    2,
    "x : Ty\n⊢ P x",
    ["branch IsA"],
  )
  Tartan::Diagnostics::Report.new([diagnostic])
end

describe Tartan::Diagnostics::Report do
  it "serializes the versioned JSON schema deterministically" do
    expected = %q({"version":1,"diagnostics":[{"code":"lean.unsolved_goals","severity":"error","message":"unsolved goals","file":"src/example.cr","line":10,"column":2,"goal":"x : Ty\n⊢ P x","trace":["branch IsA"]}]})

    diagnostic_report.to_json.should eq(expected)
  end

  it "serializes an empty report" do
    Tartan::Diagnostics::Report.new.to_json.should eq(%q({"version":1,"diagnostics":[]}))
  end

  it "renders text diagnostics" do
    text = diagnostic_report.to_text

    text.should contain("src/example.cr:10:2: error [lean.unsolved_goals] unsolved goals")
    text.should contain("  x : Ty")
    text.should contain("  ⊢ P x")
    text.should contain("  trace:\n    branch IsA")
  end

  it "returns exit code 0 for no errors" do
    Tartan::Diagnostics::Report.new.exit_code.should eq(0)
    warning = Tartan::Diagnostics::Diagnostic.new("lean.warning", "warning", "careful")
    Tartan::Diagnostics::Report.new([warning]).exit_code.should eq(0)
  end

  it "returns exit code 1 for a refuted Lean goal" do
    Tartan::Diagnostics::Report.new([Tartan::Diagnostics::Diagnostic.new("lean.error", "error", "boom")]).exit_code.should eq(1)
  end

  it "returns exit code 2 for a TARTAN error" do
    Tartan::Diagnostics::Report.new([Tartan::Diagnostics::Diagnostic.new("tartan.parse_error", "error", "bad")]).exit_code.should eq(2)
  end
end
