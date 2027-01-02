require "../spec_helper"

private def report_root : String
  File.join(Dir.tempdir, "tartan-report-#{Process.pid}-#{Random.rand(1_000_000)}")
end

private def report_span(file : String, line : Int32, column : Int32) : Tartan::IR::SourceSpan
  Tartan::IR::SourceSpan.new(file, line, column, line, column + 1)
end

private def report_premise : Tartan::IR::Hypothesis
  Tartan::IR::Hypothesis.new(
    "crystal",
    "String#frobnicate",
    "String#frobnicate -> Tartan.Ty.top",
    %(Tartan.CallTyping "String#frobnicate" Tartan.Ty.top),
  )
end

# One tree's worth of outcomes, built by hand so the spec does not need Lean.
private def report_ok : Tartan::Verify::Entry
  Tartan::Verify::Entry.new("A#ok", Tartan::Diagnostics::Report.new)
end

private def report_maybe : Tartan::Verify::Entry
  report = Tartan::Diagnostics::Report.new(
    [] of Tartan::Diagnostics::Diagnostic,
    [report_premise],
  )
  Tartan::Verify::Entry.new("A#maybe", report.with_observed(false))
end

private def report_wrong(file : String) : Tartan::Verify::Entry
  diagnostic = Tartan::Diagnostics::Diagnostic.new(
    "tartan.refuted_obligation", "error", "string is not below int", file, 4, 3,
    witness: "text : Tartan.Ty.stringTy",
  )
  report = Tartan::Diagnostics::Report.new([diagnostic], verdict: Tartan::Diagnostics::Verdict::Refuted)
  Tartan::Verify::Entry.new("A#wrong", report.with_observed(true))
end

private def report_slow(file : String) : Tartan::Verify::Entry
  diagnostic = Tartan::Diagnostics::Diagnostic.new(
    "tartan.search_limit_exceeded", "error", "the goal is too large", file, 9, 5,
  )
  report = Tartan::Diagnostics::Report.new([diagnostic], verdict: Tartan::Diagnostics::Verdict::Cutoff)
  Tartan::Verify::Entry.new("A#slow", report)
end

private def report_events(file : String) : Array(Tartan::IR::CutoffEvent)
  [Tartan::IR::CutoffEvent.new(
    Tartan::IR::CutoffReason::UnsupportedSyntax,
    "A#collect",
    "blocks are not supported: each",
    report_span(file, 12, 5),
  )]
end

private def report_outcomes(root : String) : Array(Tartan::Verify::Outcome)
  file = File.join(root, "audit.cr")
  entries = [report_ok, report_maybe, report_wrong(file), report_slow(file)]
  [Tartan::Verify::Outcome.new(file, entries, report_events(file))]
end

private def report_document(root : String) : Tartan::Report::Document
  Tartan::Report.build(report_outcomes(root), root)
end

private def with_fake_report_lake(&)
  dir = File.join(Dir.tempdir, "tartan-report-lake-#{Process.pid}-#{Random.rand(1_000_000)}")
  lake = File.join(dir, "lake")
  original = ENV["PATH"]?
  Dir.mkdir(dir)
  File.write(lake, "#!/bin/sh\nexit 0\n")
  File.chmod(lake, 0o755)
  ENV["PATH"] = "#{dir}:#{original}"
  yield
ensure
  if original
    ENV["PATH"] = original
  else
    ENV.delete("PATH")
  end
  if path = lake
    File.delete(path) if File.exists?(path)
  end
  if path = dir
    Dir.delete(path) if Dir.exists?(path)
  end
end

describe Tartan::Report do
  it "counts every verdict and keeps file-level cutoffs out of the method count" do
    summary = report_document(report_root).summary
    summary["methods"].should eq(5)
    summary["proven"].should eq(1)
    summary["conditional"].should eq(1)
    summary["refuted"].should eq(1)
    summary["cutoff"].should eq(2)
  end

  it "exits 1 for a refutation, 2 for a cutoff and 0 otherwise" do
    root = report_root
    report_document(root).exit_code.should eq(1)
    outcomes = report_outcomes(root)
    only_proven = Tartan::Verify::Outcome.new(
      File.join(root, "clean.cr"),
      [Tartan::Verify::Entry.new("A#ok", Tartan::Diagnostics::Report.new)],
    )
    Tartan::Report.build([only_proven], root).exit_code.should eq(0)
    empty = Tartan::Report.build([] of Tartan::Verify::Outcome, root)
    empty.exit_code.should eq(0)
    outcomes.size.should eq(1)
  end

  it "sorts entries by file, line and symbol and writes no absolute path" do
    root = report_root
    document = report_document(root)
    keys = document.entries.map { |entry| {entry.file, entry.line || 0, entry.symbol} }
    keys.should eq(keys.sort)
    json = document.to_json
    json.should_not contain(root)
    document.to_markdown.should_not contain(root)
    document.to_sarif.should_not contain(root)
  end

  it "produces the same document twice" do
    root = report_root
    report_document(root).to_json.should eq(report_document(root).to_json)
    report_document(root).to_markdown.should eq(report_document(root).to_markdown)
    report_document(root).to_sarif.should eq(report_document(root).to_sarif)
  end

  it "writes json with the summary, the witness and the open premise" do
    document = report_document(report_root)
    payload = JSON.parse(document.to_json)
    payload["version"].as_i.should eq(Tartan::Report::SCHEMA_VERSION)
    payload["summary"]["methods"].as_i.should eq(5)
    entries = payload["entries"].as_a
    entries.size.should eq(document.entries.size)
    refuted = entries.find { |entry| entry["symbol"] == "A#wrong" } || raise "missing refuted entry"
    refuted["verdict"].as_s.should eq("refuted")
    refuted["witness"].as_s.should contain("Tartan.Ty.stringTy")
    conditional = entries.find { |entry| entry["symbol"] == "A#maybe" } || raise "missing conditional entry"
    conditional["hypotheses"].as_a.first["contract"].as_s.should eq("String#frobnicate -> Tartan.Ty.top")
    payload["observed"].as_a.map(&.as_s).should eq(["A#wrong"])
    payload["boundary"].as_s.should contain("not a claim about runtime behaviour")
  end

  it "writes markdown that repeats the json numbers and names every non-proven verdict" do
    root = report_root
    document = report_document(root)
    summary = document.summary
    markdown = document.to_markdown
    markdown.should contain("| methods | #{summary["methods"]} |")
    markdown.should contain("| cutoff | #{summary["cutoff"]} |")
    markdown.should contain("`A#maybe`")
    markdown.should contain("1 open premise")
    markdown.should contain("String#frobnicate -> Tartan.Ty.top")
    markdown.should contain("text : Tartan.Ty.stringTy")
    markdown.should contain("cutoff.unsupported_syntax")
    markdown.should contain("tartan.search_limit_exceeded")
  end

  it "writes sarif with one rule per code and a relative physical location" do
    document = report_document(report_root)
    payload = JSON.parse(document.to_sarif)
    payload["version"].as_s.should eq("2.1.0")
    run = payload["runs"].as_a.first
    rules = run["tool"]["driver"]["rules"].as_a.map { |rule| rule["id"] }
    rules = rules.map(&.as_s)
    rules.should contain("tartan.refuted_obligation")
    rules.should contain("tartan.search_limit_exceeded")
    rules.should contain("cutoff.unsupported_syntax")
    rules.should contain("tartan.open_premise")
    results = run["results"].as_a
    results.should_not be_empty
    results.each do |result|
      uri = result["locations"].as_a.first["physicalLocation"]["artifactLocation"]["uri"].as_s
      uri.starts_with?('/').should be_false
    end
    run["properties"]["total_methods"].as_s.should eq("5")
  end

  it "leaves conditional entries out of sarif results and keeps their premises as notes" do
    payload = JSON.parse(report_document(report_root).to_sarif)
    results = payload["runs"].as_a.first["results"].as_a

    results.any? { |result| result["properties"]?.try(&.["verdict"]?) == "conditional" }.should be_false
    premises = results.select { |result| result["ruleId"].as_s == "tartan.open_premise" }
    premises.size.should eq(1)
    premises.first["level"].as_s.should eq("note")
  end

  it "reports one unreadable file as a file-level cutoff" do
    root = report_root
    document = Tartan::Report.build([] of Tartan::Verify::Outcome, root, [{File.join(root, "broken.cr"), "parse error"}])
    document.entries.first.symbol.should eq(Tartan::Frontends::Syntax::Frontend::FILE_SYMBOL)
    document.entries.first.code.should eq("cutoff.unsupported_syntax")
    document.entries.first.file.should eq("broken.cr")
    document.summary["methods"].should eq(0)
    document.exit_code.should eq(2)
  end

  it "writes the report --out names" do
    with_fake_report_lake do
      path = File.join(Dir.tempdir, "tartan-report-#{Process.pid}-#{Random.rand(1_000_000)}.json")
      begin
        code = Tartan::CLI.run(
          ["report", "samples/crystal", "--format", "json", "--out", path],
          IO::Memory.new,
          IO::Memory.new,
        )
        code.should eq(0)
        payload = JSON.parse(File.read(path))
        payload["summary"]["proven"].as_i.should eq(2)
        payload["entries"].as_a.first["file"].as_s.should eq("samples/crystal/demo.cr")
      ensure
        File.delete(path) if File.exists?(path)
      end
    end
  end
end
