require "../spec_helper"

private def coverage_entry(file : String, symbol : String, verdict : String, hypotheses : Int32 = 0) : Tartan::Coverage::Entry
  Tartan::Coverage::Entry.new(file, symbol, verdict, hypotheses)
end

private def coverage_baseline(entries : Array(Tartan::Coverage::Entry)) : Tartan::Coverage::Report
  Tartan::Coverage::Report.build(entries)
end

describe Tartan::Coverage::Differ do
  it "passes when the run matches the baseline" do
    entries = [coverage_entry("a.cr", "A#f", "proven"), coverage_entry("a.cr", "A#g", "proven")]
    diff = Tartan::Coverage::Differ.compare(coverage_baseline(entries), coverage_baseline(entries))

    diff.passed?.should be_true
    diff.regressions.should be_empty
  end

  it "fails when a method loses confidence" do
    before = coverage_baseline([coverage_entry("a.cr", "A#f", "proven")])
    after = coverage_baseline([coverage_entry("a.cr", "A#f", "conditional", 1)])

    diff = Tartan::Coverage::Differ.compare(before, after)

    diff.passed?.should be_false
    diff.regressions.map(&.kind).should contain("method.verdict_regressed")
    diff.regressions.first.message.should contain("regressed from proven to conditional")
  end

  it "fails when a new method is refuted" do
    before = coverage_baseline([coverage_entry("a.cr", "A#f", "proven")])
    after = coverage_baseline([
      coverage_entry("a.cr", "A#f", "proven"),
      coverage_entry("a.cr", "A#bad", "refuted"),
    ])

    diff = Tartan::Coverage::Differ.compare(before, after)

    diff.passed?.should be_false
    diff.regressions.map(&.kind).should contain("method.new_refuted")
  end

  it "allows a new method that the frontend cut off" do
    before = coverage_baseline([coverage_entry("a.cr", "A#f", "proven")])
    after = coverage_baseline([
      coverage_entry("a.cr", "A#f", "proven"),
      coverage_entry("a.cr", "A#g", "cutoff"),
    ])

    diff = Tartan::Coverage::Differ.compare(before, after)

    diff.passed?.should be_true
    diff.notes.should_not be_empty
  end

  it "does not gate on a ratio that moved because a new file was added" do
    before = coverage_baseline([coverage_entry("a.cr", "A#f", "proven")])
    after = coverage_baseline([
      coverage_entry("a.cr", "A#f", "proven"),
      coverage_entry("b.cr", "B#f", "cutoff"),
      coverage_entry("b.cr", "B#g", "cutoff"),
      coverage_entry("b.cr", "B#h", "cutoff"),
    ])

    diff = Tartan::Coverage::Differ.compare(before, after)

    diff.passed?.should be_true
    after.proven_ratio.should be < before.proven_ratio
  end

  it "fails when an existing file loses proven methods" do
    before = coverage_baseline([
      coverage_entry("a.cr", "A#f", "proven"),
      coverage_entry("a.cr", "A#g", "proven"),
    ])
    after = coverage_baseline([
      coverage_entry("a.cr", "A#f", "proven"),
      coverage_entry("a.cr", "A#g", "cutoff"),
    ])

    diff = Tartan::Coverage::Differ.compare(before, after)

    diff.passed?.should be_false
    diff.regressions.map(&.kind).should contain("file.proven_ratio_dropped")
  end

  it "fails when open hypotheses grow on a conditional method" do
    before = coverage_baseline([coverage_entry("a.cr", "A#f", "conditional", 1)])
    after = coverage_baseline([coverage_entry("a.cr", "A#f", "conditional", 3)])

    diff = Tartan::Coverage::Differ.compare(before, after)

    diff.passed?.should be_false
    diff.regressions.map(&.kind).should contain("method.hypotheses_increased")
  end

  it "fails when refuted methods appear in another file" do
    before = coverage_baseline([coverage_entry("a.cr", "A#f", "proven")])
    after = coverage_baseline([
      coverage_entry("a.cr", "A#f", "proven"),
      coverage_entry("b.cr", "B#f", "refuted"),
    ])

    diff = Tartan::Coverage::Differ.compare(before, after)

    diff.passed?.should be_false
    diff.regressions.map(&.kind).should contain("summary.refuted_increased")
  end

  it "fails when a proven method disappears" do
    before = coverage_baseline([
      coverage_entry("a.cr", "A#f", "proven"),
      coverage_entry("a.cr", "A#g", "proven"),
    ])
    after = coverage_baseline([coverage_entry("a.cr", "A#f", "proven")])

    diff = Tartan::Coverage::Differ.compare(before, after)

    diff.passed?.should be_false
    diff.regressions.map(&.kind).should contain("method.removed")
  end

  it "reads the schema 3 document it writes" do
    report = Tartan::Coverage::Report.build([
      coverage_entry("a.cr", "A#f", "proven"),
      Tartan::Coverage::Entry.new("a.cr", "A#g", "cutoff", 0, "cutoff.unsupported_syntax"),
    ])
    loaded = Tartan::Coverage::Report.from_json(report.to_pretty_json)

    loaded.methods.should eq(report.methods)
    loaded.cutoffs_by_reason.should eq(report.cutoffs_by_reason)
    loaded.total_methods.should eq(2)
  end
end
