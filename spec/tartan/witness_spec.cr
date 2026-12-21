require "../spec_helper"

private def witness_source(source : String) : Tartan::Diagnostics::Report
  Tartan::Verify.source(source, "witness.cr", lake: nil).entries.first.report
end

describe "refutation witnesses" do
  it "names a finite value of the inferred primitive type" do
    report = witness_source("class W\n  def value : String\n    1\n  end\nend\n")
    report.verdict.should eq(Tartan::Diagnostics::Verdict::Refuted)
    diagnostic = report.diagnostics.first
    diagnostic.witness.should eq("1 : Tartan.Ty.intTy is not a Tartan.Ty.stringTy")
  end

  it "covers nil, boolean, float, string and symbol values" do
    cases = {
      "class W\n  def value : String\n    nil\n  end\nend\n"     => "nil : Tartan.Ty.nilTy is not a Tartan.Ty.stringTy",
      "class W\n  def value : Int32\n    true\n  end\nend\n"     => "true : Tartan.Ty.boolTy is not a Tartan.Ty.intTy",
      "class W\n  def value : Int32\n    1.5\n  end\nend\n"      => "1.5 : Tartan.Ty.floatTy is not a Tartan.Ty.intTy",
      "class W\n  def value : Int32\n    \"text\"\n  end\nend\n" => %("text" : Tartan.Ty.stringTy is not a Tartan.Ty.intTy),
      "class W\n  def value : String\n    :ready\n  end\nend\n"  => ":ready : Tartan.Ty.symbolTy is not a Tartan.Ty.stringTy",
    }
    cases.each do |source, witness|
      report = witness_source(source)
      report.verdict.should eq(Tartan::Diagnostics::Verdict::Refuted)
      report.diagnostics.first.witness.should eq(witness)
    end
  end

  it "writes the witness in text and JSON" do
    report = witness_source("class W\n  def value : String\n    1\n  end\nend\n")
    report.to_text.should contain("witness: 1 : Tartan.Ty.intTy is not a Tartan.Ty.stringTy")
    JSON.parse(report.to_json)["diagnostics"].as_a.first["witness"].as_s.should eq(
      "1 : Tartan.Ty.intTy is not a Tartan.Ty.stringTy",
    )
  end

  it "keeps the field null on a cutoff that is not a refutation" do
    report = witness_source("class W\n  def value : String\n    if 1.is_a?(String)\n      \"text\"\n    else\n      1\n    end\n  end\nend\n")
    report.verdict.should eq(Tartan::Diagnostics::Verdict::Cutoff)
    report.diagnostics.first.witness.should be_nil
  end
end
