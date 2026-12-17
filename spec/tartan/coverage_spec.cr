require "../spec_helper"

private def coverage_translate(source : String, file : String = "sample.cr")
  Tartan::Frontends::Crystal::Frontend.translate(source, file)
end

private def cutoff_entry(file : String, event : Tartan::IR::CutoffEvent) : Tartan::Coverage::Entry
  Tartan::Coverage::Entry.new(file, event.symbol, "cutoff", 0, event.reason.to_token)
end

private def reason_key(reason : Tartan::IR::CutoffReason) : String
  reason.to_token
end

describe Tartan::Coverage::Report do
  it "counts every method exactly once as a method or a cutoff" do
    source = "def ok : Int32\n  1 + 2\nend\ndef typed(x : Int32) : Int32\n  x + 1\nend\n" \
             "def missing(x) : Int32\n  x\nend\ndef dyn(x : Foo) : Int32\n  x.bar\nend"
    result = coverage_translate(source)

    result.defs.should eq(4)
    result.cutoffs.size.should eq(1)
    (result.defs - result.cutoffs.size).should eq(result.methods.size)
  end

  it "reports every cutoff reason key even when its count is zero" do
    report = Tartan::Coverage::Report.build(
      [Tartan::Coverage::Entry.new("sample.cr", "ok", "proven")],
    )

    report.cutoffs_by_reason.keys.should eq(
      Tartan::IR::CutoffReason.values.map { |reason| reason_key(reason) },
    )
    report.cutoffs_by_reason.values.sum.should eq(0)
  end

  # Premises on a cutoff are still premises: a method that only restates its goal
  # is a cutoff, and its premises must not vanish from the totals.
  it "counts the premises of a cutoff" do
    cutoff = Tartan::Coverage::Entry.new("sample.rb", "A#f", "cutoff", 3, "cutoff.missing_contract")
    report = Tartan::Coverage::Report.build([cutoff])

    report.summary.unproven_hypotheses_total.should eq(3)
    report.summary.cutoff.should eq(1)
  end

  it "classifies a missing parameter type as missing_contract" do
    result = coverage_translate("def f(x) : Int32\n  x\nend")

    result.cutoffs.first.reason.should eq(Tartan::IR::CutoffReason::MissingContract)
  end

  it "classifies a block as unsupported_syntax" do
    result = coverage_translate("def f(xs : Array(Int32)) : Int32\n  xs.each { |x| x }\nend")

    result.cutoffs.first.reason.should eq(Tartan::IR::CutoffReason::UnsupportedSyntax)
  end

  it "classifies method_missing as metaprogramming" do
    result = coverage_translate("def method_missing(name : Symbol) : Int32\n  1\nend")

    result.cutoffs.first.reason.should eq(Tartan::IR::CutoffReason::Metaprogramming)
  end

  it "ignores a top-level require without losing the method" do
    result = coverage_translate("require \"json\"\n\ndef f : Int32\n  1 + 2\nend")

    result.defs.should eq(1)
    result.cutoffs.should be_empty
    result.file_cutoffs.should be_empty
  end

  it "keeps a conditional method apart from a proven one" do
    conditional = Tartan::Coverage::Entry.new("sample.cr", "A#f", "conditional", 2)
    report = Tartan::Coverage::Report.build(
      [Tartan::Coverage::Entry.new("sample.cr", "A#g", "proven"), conditional],
    )

    report.proven.should eq(1)
    report.conditional.should eq(1)
    report.unproven_hypotheses_total.should eq(2)
    report.proven_ratio.should eq(0.5)
    report.effective_proven_ratio.should eq(1.0)
  end

  it "sorts methods by file and symbol so two runs produce the same bytes" do
    entries = [
      Tartan::Coverage::Entry.new("b.cr", "B#f", "proven"),
      Tartan::Coverage::Entry.new("a.cr", "A#z", "proven"),
      Tartan::Coverage::Entry.new("a.cr", "A#a", "proven"),
    ]
    first = Tartan::Coverage::Report.build(entries).to_json
    second = Tartan::Coverage::Report.build(entries.reverse).to_json

    first.should eq(second)
  end

  it "renders the report as json with a version, a summary and methods" do
    json = Tartan::Coverage::Report.build(
      [cutoff_entry("sample.cr", coverage_translate("def f(x) : Int32\n  x\nend").cutoffs.first)],
    ).to_json

    json.should contain(%("schema_version":4))
    json.should contain(%("summary":{"total_methods":1))
    json.should contain(%("cutoff.missing_contract":1))
    json.should contain(%("methods":[{"file":"sample.cr","symbol":"f","verdict":"cutoff"))
  end

  # Lean proves the type a method carries, not its body, so a proof and a cutoff
  # inside the body are two facts about one method.  Counting both would make
  # `total_methods` a count of diagnostics and the denominator depend on whether
  # a file-level run happened to fail.
  it "keeps one entry per method when a run reports it twice" do
    proven = Tartan::Coverage::Entry.new("sample.rb", "A#f", "proven", 2)
    cut_off = Tartan::Coverage::Entry.new("sample.rb", "A#f", "cutoff", 0, "cutoff.unsupported_syntax")
    report = Tartan::Coverage::Report.build([proven, cut_off])

    report.total_methods.should eq(1)
    report.proven.should eq(1)
    report.cutoff.should eq(0)
    report.summary.unproven_hypotheses_total.should eq(2)
    report.methods.first.cutoff_reason.should be_nil
  end

  # Two cutoffs for one method: the reason that names the construct is the one
  # a reader can act on, and the proof-search and missing-contract reasons only
  # say the proof was not reached.
  it "prefers a reason that names a construct over a fallback one" do
    first = Tartan::Coverage::Entry.new("sample.rb", "A#f", "cutoff", 1, "cutoff.missing_contract")
    second = Tartan::Coverage::Entry.new("sample.rb", "A#f", "cutoff", 4, "cutoff.unsupported_syntax")
    report = Tartan::Coverage::Report.build([first, second])

    report.total_methods.should eq(1)
    report.cutoff.should eq(1)
    report.cutoffs_by_reason["cutoff.unsupported_syntax"].should eq(1)
    report.cutoffs_by_reason["cutoff.missing_contract"].should eq(0)
    report.summary.unproven_hypotheses_total.should eq(4)
  end

  it "keeps the weaker of two proofs for one method" do
    report = Tartan::Coverage::Report.build(
      [
        Tartan::Coverage::Entry.new("sample.rb", "A#f", "proven"),
        Tartan::Coverage::Entry.new("sample.rb", "A#f", "conditional", 1),
      ],
    )

    report.total_methods.should eq(1)
    report.conditional.should eq(1)
    report.proven.should eq(0)
  end

  it "recomputes the summary from the methods when it loads a baseline" do
    report = Tartan::Coverage::Report.build(
      [Tartan::Coverage::Entry.new("sample.cr", "f", "proven")],
    )
    tampered = report.to_json.sub(%("proven":1), %("proven":99))
    loaded = Tartan::Coverage::Report.from_json(tampered)

    loaded.proven.should eq(1)
    loaded.total_methods.should eq(1)
  end

  it "documents every cutoff reason with an example" do
    path = File.join(Dir.current, "COVERAGE.md")
    docs = File.read(path)
    Tartan::IR::CutoffReason.each do |reason|
      row = docs.lines.find(&.starts_with?("| `#{reason.to_token}` |"))
      row.should_not be_nil
      row.to_s.split('|').count { |cell| !cell.strip.empty? }.should eq(3)
      row.to_s.split('|')[3].strip.should_not be_empty
    end
  end
end
