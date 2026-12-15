require "../spec_helper"

private def sarif_report_with_diagnostic : Tartan::Diagnostics::Report
  diagnostic = Tartan::Diagnostics::Diagnostic.new(
    "lean.unsolved_goals",
    "error",
    "unsolved goals",
    "src/example.cr",
    10,
    2,
    "⊢ Tartan.Subtype Tartan.Ty.intTy Tartan.Ty.stringTy",
    ["return Tartan.Ty.intTy"],
  )
  Tartan::Diagnostics::Report.new([diagnostic], verdict: Tartan::Diagnostics::Verdict::Refuted)
end

private def sarif_hypothesis : Tartan::IR::Hypothesis
  Tartan::IR::Hypothesis.new(
    "crystal",
    "String#frobnicate",
    "String#frobnicate -> Tartan.Ty.top",
    %(Tartan.CallTyping "String#frobnicate" Tartan.Ty.top),
  )
end

private def sarif_parse(document : String) : JSON::Any
  parsed = JSON.parse(document)
  parsed["$schema"].as_s.should eq("https://json.schemastore.org/sarif-2.1.0.json")
  parsed["version"].as_s.should eq("2.1.0")
  parsed
end

private def sarif_reports(symbol : String, report : Tartan::Diagnostics::Report) : Array(Tuple(String?, Tartan::Diagnostics::Report))
  reports = [] of Tuple(String?, Tartan::Diagnostics::Report)
  reports << {symbol, report}
  reports
end

private def sarif_rule_ids(run : JSON::Any) : Array(String)
  run["tool"]["driver"]["rules"].as_a.map(&.["id"].as_s)
end

describe Tartan::SARIF do
  it "maps diagnostics to results with rules, levels and regions" do
    document = Tartan::SARIF.log(sarif_reports("verify_me", sarif_report_with_diagnostic))
    parsed = sarif_parse(document)
    run = parsed["runs"].as_a.first

    run["tool"]["driver"]["name"].as_s.should eq("tartan")
    run["tool"]["driver"]["version"].as_s.should eq(Tartan::VERSION)
    sarif_rule_ids(run).should eq(["lean.unsolved_goals"])

    result = run["results"].as_a.first
    result["ruleId"].as_s.should eq("lean.unsolved_goals")
    result["level"].as_s.should eq("error")
    result["message"]["text"].as_s.should eq("unsolved goals")
    location = result["locations"].as_a.first["physicalLocation"]
    location["artifactLocation"]["uri"].as_s.should eq("src/example.cr")
    location["region"]["startLine"].as_i.should eq(10)
    location["region"]["startColumn"].as_i.should eq(2)
    result["properties"]["symbol"].as_s.should eq("verify_me")
    result["properties"]["goal"].as_s.should contain("Tartan.Subtype")
    result["properties"]["trace"].as_a.map(&.as_s).should eq(["return Tartan.Ty.intTy"])
  end

  it "reports open premises as notes with their ids" do
    report = Tartan::Diagnostics::Report.new([] of Tartan::Diagnostics::Diagnostic, [sarif_hypothesis])
    document = Tartan::SARIF.log(sarif_reports("verify_me", report))
    run = sarif_parse(document)["runs"].as_a.first

    result = run["results"].as_a.first
    result["ruleId"].as_s.should eq("tartan.open_premise")
    result["level"].as_s.should eq("note")
    result["properties"]["id"].as_s.should eq(sarif_hypothesis.id)
    result["properties"]["lean_prop"].as_s.should eq(sarif_hypothesis.lean_prop)
    sarif_rule_ids(run).should eq(["tartan.open_premise"])
  end

  it "reports cutoffs with their span, reason and hint" do
    span = Tartan::IR::SourceSpan.new("src/sample.cr", 4, 3, 4, 12)
    cutoff = Tartan::IR::CutoffEvent.new(
      Tartan::IR::CutoffReason::MissingContract,
      "Calc#max",
      "no contract for call String#frobnicate",
      span,
    )
    document = Tartan::SARIF.from_cutoffs([cutoff], {"file" => "src/sample.cr"})
    run = sarif_parse(document)["runs"].as_a.first

    result = run["results"].as_a.first
    result["ruleId"].as_s.should eq("cutoff.missing_contract")
    result["level"].as_s.should eq("warning")
    result["message"]["text"].as_s.should contain("Calc#max")
    region = result["locations"].as_a.first["physicalLocation"]["region"]
    region["startLine"].as_i.should eq(4)
    region["startColumn"].as_i.should eq(3)
    result["properties"]["hint"].as_s.should eq(Tartan::IR::CutoffReason::MissingContract.hint)
    sarif_rule_ids(run).should eq(["cutoff.missing_contract"])
    run["properties"]["file"].as_s.should eq("src/sample.cr")
  end

  it "maps coverage entries to refuted and cutoff results" do
    entries = [
      Tartan::Coverage::Entry.new("lib/a.rb", "A#bad", "refuted"),
      Tartan::Coverage::Entry.new("lib/a.rb", "A#hard", "cutoff", 0, "cutoff.search_limit_exceeded"),
      Tartan::Coverage::Entry.new("lib/a.rb", "A#fine", "proven"),
    ]
    report = Tartan::Coverage::Report.new(entries)
    run = sarif_parse(Tartan::SARIF.from_coverage(report))["runs"].as_a.first

    results = run["results"].as_a
    results.map(&.["ruleId"].as_s).should eq(["tartan.refuted_obligation", "cutoff.search_limit_exceeded"])
    results.map(&.["level"].as_s).should eq(["error", "warning"])
    run["properties"]["total_methods"].as_s.should eq("3")
    sarif_rule_ids(run).should contain("tartan.refuted_obligation")
    sarif_rule_ids(run).should contain("cutoff.search_limit_exceeded")
  end

  it "maps violated premises to errors" do
    premise = Tartan::Premises::Premise.new("MAX_SIZE", Tartan::IR::Type::IntTy.new, "Calc", "Calc#max")
    check = Tartan::Premises::Check.new(premise, Tartan::Premises::Outcome::Violated, "String")
    report = Tartan::Premises::Runner::Report.new([check], "", "", 0)
    run = sarif_parse(Tartan::SARIF.from_premises("lib/calc.rb", report))["runs"].as_a.first

    result = run["results"].as_a.first
    result["ruleId"].as_s.should eq("tartan.premise_violated")
    result["level"].as_s.should eq("error")
    result["message"]["text"].as_s.should contain("Calc::MAX_SIZE")
    result["locations"].as_a.first["physicalLocation"]["artifactLocation"]["uri"].as_s.should eq("lib/calc.rb")
  end

  it "produces a valid empty log when nothing was reported" do
    run = sarif_parse(Tartan::SARIF.log)["runs"].as_a.first

    run["results"].as_a.should be_empty
    run["tool"]["driver"]["rules"].as_a.should be_empty
  end
end
