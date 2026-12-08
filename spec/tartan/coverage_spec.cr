require "../spec_helper"

private def coverage_translate(source : String, file : String = "sample.cr")
  Tartan::Frontends::Crystal::Frontend.translate(source, file)
end

private def coverage_report(source : String) : Tartan::Coverage::Report
  Tartan::Coverage::Report.for(coverage_translate(source))
end

private def reason_key(reason : Tartan::IR::CutoffReason) : String
  reason.to_token
end

describe Tartan::Coverage::Report do
  it "counts every method exactly once as a method or a cutoff" do
    source = "def ok : Int32\n  1 + 2\nend\ndef typed(x : Int32) : Int32\n  x + 1\nend\n" \
             "def missing(x) : Int32\n  x\nend\ndef dyn(x : Foo) : Int32\n  x.bar\nend"
    report = coverage_report(source)
    report.total_methods.should eq(4)
    report.cutoff.should eq(1)
    report.proven.should eq(0)
    report.cutoffs_by_reason.values.sum.should eq(report.cutoff)
  end

  it "reports every cutoff reason key even when its count is zero" do
    report = coverage_report("def ok : Int32\n  1 + 2\nend")
    report.cutoffs_by_reason.keys.should eq(
      Tartan::IR::CutoffReason.values.map { |reason| reason_key(reason) },
    )
    report.cutoffs_by_reason.values.sum.should eq(0)
  end

  it "classifies a missing parameter type as missing_contract" do
    report = coverage_report("def f(x) : Int32\n  x\nend")
    report.cutoffs_by_reason[reason_key(Tartan::IR::CutoffReason::MissingContract)].should eq(1)
  end

  it "classifies a block as unsupported_syntax" do
    report = coverage_report("def f(xs : Array(Int32)) : Int32\n  xs.each { |x| x }\nend")
    report.cutoffs_by_reason[reason_key(Tartan::IR::CutoffReason::UnsupportedSyntax)].should eq(1)
  end

  it "classifies method_missing as metaprogramming" do
    report = coverage_report("def method_missing(name : Symbol) : Int32\n  1\nend")
    report.cutoffs_by_reason[reason_key(Tartan::IR::CutoffReason::Metaprogramming)].should eq(1)
  end

  it "reports a top-level require as a file cutoff outside the method total" do
    report = coverage_report("require \"json\"\n\ndef f : Int32\n  1 + 2\nend")
    report.total_methods.should eq(1)
    report.cutoff.should eq(0)
    report.file_events.size.should eq(1)
    report.file_events.first.reason.should eq(Tartan::IR::CutoffReason::ExternalDependency)
  end

  it "renders the report as json with a version and a coverage object" do
    json = coverage_report("def f(x) : Int32\n  x\nend").to_json
    json.should contain(%("version":2))
    json.should contain(%("coverage":{"total_methods":1))
    json.should contain(%("cutoff.missing_contract":1))
  end
end
