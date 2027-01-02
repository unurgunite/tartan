require "../spec_helper"

private def batch_proven_method(name : String, owner : String) : Tartan::IR::Method
  Tartan::IR::Method.new(
    name,
    [] of Tartan::IR::Parameter,
    Tartan::IR::Type::StringTy.new,
    Tartan::IR::Literal.new("x"),
    owner: owner,
  )
end

private def batch_refuted_method : Tartan::IR::Method
  Tartan::IR::Method.new(
    "wrong",
    [] of Tartan::IR::Parameter,
    Tartan::IR::Type::StringTy.new,
    Tartan::IR::Literal.new(1),
    owner: "Bad",
  )
end

private def lean_available? : Bool
  !Process.find_executable("lake").nil?
end

describe Tartan::Backends::Lean4::BatchEmitter do
  it "keeps two same-named methods apart in one module" do
    batch = Tartan::Backends::Lean4::BatchEmitter.new([
      batch_proven_method("label", "A"),
      batch_proven_method("label", "B"),
    ])

    batch.items.map(&.namespace).should eq(["Tartan.Batch.M0", "Tartan.Batch.M1"])
    batch.source.lines.count(&.starts_with?("namespace ")).should eq(2)
    batch.source.lines.count(&.starts_with?("import ")).should eq(3)
    batch.source.lines.count(&.starts_with?("import Tartan.IR")).should eq(1)
  end

  it "imports Hypotheses once when any method has a premise" do
    hypothesis = Tartan::IR::Hypothesis.new("crystal", "String#frob", "String", "True")
    conditional = Tartan::IR::Method.new(
      "frob",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::StringTy.new,
      Tartan::IR::Literal.new("x"),
      hypotheses: [hypothesis],
    )
    batch = Tartan::Backends::Lean4::BatchEmitter.new([batch_proven_method("label", "A"), conditional])

    batch.source.lines.count(&.starts_with?("import Tartan.Hypotheses")).should eq(1)
    batch.source.should contain("(_h1 : True)")
  end

  it "compiles as one Lean module" do
    pending!("lake is not on PATH") unless lean_available?
    batch = Tartan::Backends::Lean4::BatchEmitter.new([
      batch_proven_method("label", "A"),
      batch_proven_method("label", "B"),
    ])

    Tartan::Diagnostics::LeanRunner.run("lake", write_batch(batch.source), tartan_lean_dir).success?.should be_true
  end
end

describe Tartan::Diagnostics::BatchRunner do
  it "splits a rejected batch in half instead of re-running every method" do
    report_batch_workspace do |workspace|
      counter = File.tempname("tartan-batch-runs")
      lake = report_batch_selective_lake(counter, "bad")
      methods = (0...8).map { |index| batch_proven_method("label#{index}", "C#{index}") }
      methods[3] = batch_proven_method("bad", "C3")

      accepted = Tartan::Diagnostics::BatchRunner.accepted(methods, lake, workspace)

      accepted.should eq([true, true, false, false, true, true, true, true])
      File.read(counter).lines.size.should eq(5)
    end
  end

  it "splits a batch over the byte budget without starting Lean for the oversized attempt" do
    report_batch_workspace do |workspace|
      counter = File.tempname("tartan-batch-runs")
      lake = report_batch_lake(counter)
      methods = (0...4).map { |index| batch_proven_method("label#{index}", "C#{index}") }
      limit = Tartan::Diagnostics::BatchRunner.source_bytes(methods[0, 2]) || raise("batch emitter refused a simple method")

      with_batch_limit(limit.to_s) do
        accepted = Tartan::Diagnostics::BatchRunner.accepted(methods, lake, workspace)

        accepted.should eq([true, true, true, true])
        File.read(counter).lines.size.should eq(2)
      end
    end
  end
end

describe Tartan::Coverage::BatchVerifier do
  it "gives the same verdicts as one run per method after a failed batch" do
    pending!("lake is not on PATH") unless lean_available?
    methods = [batch_proven_method("label", "A"), batch_refuted_method]
    verifier = Tartan::Coverage::BatchVerifier.new("lake")

    entries = verifier.verify("sample.cr", methods, [] of Tartan::IR::CutoffEvent)

    entries.map { |entry| {entry.symbol, entry.verdict} }.should eq([
      {"A#label", "proven"},
      {"Bad#wrong", "refuted"},
    ])
  end

  # A method whose goal is Top proves nothing, so it must not be batched with the
  # ones Lean can accept: the batch would succeed and every such method would be
  # counted as proven.
  it "counts a goal of Top as a cutoff instead of a proof" do
    method = Tartan::IR::Method.new(
      "opaque", [] of Tartan::IR::Parameter, Tartan::IR::Type::Top.new, Tartan::IR::Literal.new(nil),
    )

    entries = Tartan::Coverage::BatchVerifier.new("lake").verify("sample.rb", [method], [] of Tartan::IR::CutoffEvent)

    entries.map { |entry| {entry.symbol, entry.verdict, entry.cutoff_reason} }.should eq([
      {"opaque", "cutoff", "cutoff.missing_contract"},
    ])
  end

  # The same reasoning covers premises that restate the goal: Lean would accept
  # the module and the report would call it conditional, which reads as coverage.
  it "counts a method that only restates its goal as a cutoff" do
    hypothesis = Tartan::IR::Hypothesis.new(
      "ruby",
      "helper",
      "helper -> Tartan.Ty.stringTy",
      %(Tartan.CallTyping "helper" (Tartan.Ty.stringTy)),
    )
    method = Tartan::IR::Method.new(
      "label",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::StringTy.new,
      Tartan::IR::Literal.new("x"),
      hypotheses: [hypothesis],
    )

    entries = Tartan::Coverage::BatchVerifier.new("lake").verify("sample.rb", [method], [] of Tartan::IR::CutoffEvent)

    entries.map { |entry| {entry.symbol, entry.verdict, entry.unproven_hypotheses, entry.cutoff_reason} }.should eq([
      {"label", "cutoff", 1, "cutoff.missing_contract"},
    ])
  end

  it "includes a method that restates its goal in the batch and keeps its cutoff" do
    report_batch_cache do
      report_batch_workspace do |workspace|
        counter = File.tempname("tartan-batch-runs")
        lake = report_batch_namespace_lake(counter)
        hypothesis = Tartan::IR::Hypothesis.new(
          "ruby",
          "helper",
          "helper -> Tartan.Ty.stringTy",
          %(Tartan.CallTyping "helper" (Tartan.Ty.stringTy)),
        )
        tautological = Tartan::IR::Method.new(
          "label",
          [] of Tartan::IR::Parameter,
          Tartan::IR::Type::StringTy.new,
          Tartan::IR::Literal.new("x"),
          hypotheses: [hypothesis],
        )
        simple = batch_proven_method("label", "A")

        entries = Tartan::Coverage::BatchVerifier.new(lake, workspace).verify(
          "sample.rb",
          [simple, tautological],
          [] of Tartan::IR::CutoffEvent,
        )

        entries.map { |entry| {entry.symbol, entry.verdict, entry.cutoff_reason} }.should eq([
          {"A#label", "proven", nil},
          {"label", "cutoff", "cutoff.missing_contract"},
        ])
        lines = File.read(counter).lines
        lines.size.should eq(2)
        lines.first.should eq("run")
        lines.last.should eq("namespaces 2")
      end
    end
  end

  it "splits a failed batch instead of verifying every method one by one" do
    report_batch_cache do
      report_batch_workspace do |workspace|
        counter = File.tempname("tartan-batch-runs")
        lake = report_batch_selective_lake(counter, "bad")
        methods = (0...8).map { |index| batch_proven_method("label#{index}", "C#{index}") }
        methods[3] = batch_proven_method("bad", "C3")

        entries = Tartan::Coverage::BatchVerifier.new(lake, workspace).verify(
          "sample.rb",
          methods,
          [] of Tartan::IR::CutoffEvent,
        )

        entries.count { |entry| entry.verdict == "proven" }.should eq(7)
        entries.count { |entry| entry.verdict == "cutoff" }.should eq(1)
        File.read(counter).lines.size.should eq(7)
      end
    end
  end

  it "keeps a cutoff the frontend recorded" do
    pending!("lake is not on PATH") unless lean_available?
    cutoff = Tartan::IR::CutoffEvent.new(Tartan::IR::CutoffReason::UnsupportedSyntax, "A#each", "blocks")
    verifier = Tartan::Coverage::BatchVerifier.new("lake")

    entries = verifier.verify("sample.cr", [] of Tartan::IR::Method, [cutoff])

    entries.size.should eq(1)
    entries.first.verdict.should eq("cutoff")
    entries.first.cutoff_reason.should eq("cutoff.unsupported_syntax")
  end
end

private def write_batch(source : String) : String
  path = File.join(Dir.tempdir, "tartan-batch-#{Process.pid}-#{Random.rand(1_000_000)}.lean")
  File.write(path, source)
  path
end

private def tartan_lean_dir : String
  File.join(Dir.current, "lean")
end

private def report_batch_workspace(&)
  root = File.tempname("tartan-report-batch")
  Dir.mkdir_p(root)
  File.write(File.join(root, "lakefile.lean"), "")
  begin
    yield root
  ensure
    lakefile = File.join(root, "lakefile.lean")
    File.delete(lakefile) if File.exists?(lakefile)
    Dir.delete(root) if Dir.exists?(root)
  end
end

private def report_batch_lake(counter : String, code : Int32 = 0) : String
  dir = File.tempname("tartan-report-lake")
  Dir.mkdir_p(dir)
  path = File.join(dir, "lake")
  File.write(path, "#!/bin/sh\necho run >> #{counter}\nexit #{code}\n")
  File.chmod(path, 0o755)
  path
end

private def report_batch_selective_lake(counter : String, failing : String) : String
  dir = File.tempname("tartan-report-lake")
  Dir.mkdir_p(dir)
  path = File.join(dir, "lake")
  File.write(path, <<-SH)
    #!/bin/sh
    echo run >> #{counter}
    last=""
    for arg in "$@"; do last="$arg"; done
    if grep -q "def #{failing}" "$last"; then exit 1; fi
    exit 0
    SH
  File.chmod(path, 0o755)
  path
end

private def report_batch_namespace_lake(counter : String) : String
  dir = File.tempname("tartan-report-lake")
  Dir.mkdir_p(dir)
  path = File.join(dir, "lake")
  File.write(path, <<-SH)
    #!/bin/sh
    echo run >> #{counter}
    last=""
    for arg in "$@"; do last="$arg"; done
    echo "namespaces $(grep -c '^namespace ' "$last")" >> #{counter}
    exit 0
    SH
  File.chmod(path, 0o755)
  path
end

private def with_batch_limit(value : String, &)
  original = ENV["TARTAN_MAX_BATCH_BYTES"]?
  ENV["TARTAN_MAX_BATCH_BYTES"] = value
  begin
    yield
  ensure
    if original
      ENV["TARTAN_MAX_BATCH_BYTES"] = original
    else
      ENV.delete("TARTAN_MAX_BATCH_BYTES")
    end
  end
end

private def report_batch_source : String
  "def label : String\n  \"x\"\nend\n\ndef other : String\n  \"y\"\nend\n"
end

private def report_batch_cache(&)
  previous = ENV["TARTAN_CACHE_DIR"]?
  path = File.tempname("tartan-report-cache")
  Dir.mkdir_p(path)
  ENV["TARTAN_CACHE_DIR"] = path
  begin
    yield
  ensure
    ENV.delete("TARTAN_CACHE_DIR")
    ENV["TARTAN_CACHE_DIR"] = previous if previous
  end
end

describe Tartan::Verify do
  it "checks every method of a file in one Lean run" do
    report_batch_cache do
      report_batch_workspace do |workspace|
        counter = File.tempname("tartan-report-runs")
        lake = report_batch_lake(counter)
        outcome = Tartan::Verify.source(report_batch_source, "sample.cr", lake: lake, workspace: workspace)

        outcome.entries.map(&.report.verdict).should eq([Tartan::Diagnostics::Verdict::Proven, Tartan::Diagnostics::Verdict::Proven])
        File.read(counter).lines.size.should eq(1)
      end
    end
  end

  it "falls back to one run per method when the batch fails" do
    report_batch_cache do
      report_batch_workspace do |workspace|
        counter = File.tempname("tartan-report-runs")
        lake = report_batch_lake(counter, 1)
        outcome = Tartan::Verify.source(report_batch_source, "sample.cr", lake: lake, workspace: workspace)

        outcome.entries.size.should eq(2)
        File.read(counter).lines.size.should eq(3)
      end
    end
  end

  it "includes a method that restates its goal in the batch and keeps its cutoff" do
    report_batch_cache do
      report_batch_workspace do |workspace|
        counter = File.tempname("tartan-report-runs")
        lake = report_batch_namespace_lake(counter)
        declarations = Tartan::Contracts::Declarations.from_json(<<-JSON)
          {"schema_version":1,"source":"rbs","methods":[
            {"owner":"Calc","method":"label","params":[],"return_type":"String"},
            {"owner":"Calc","method":"ok","params":[],"return_type":"Int"}
          ]}
          JSON
        source = "class Calc\n  def label\n    helper\n  end\n\n  def ok\n    1\n  end\nend\n"

        outcome = Tartan::Verify.source(source, "sample.cr", declarations, lake: lake, workspace: workspace)

        entries = outcome.entries.map do |entry|
          {entry.symbol, entry.report.verdict, entry.report.diagnostics.first?.try(&.code)}
        end
        entries.should eq([
          {"Calc#label", Tartan::Diagnostics::Verdict::Cutoff, "tartan.tautological_premises"},
          {"Calc#ok", Tartan::Diagnostics::Verdict::Proven, nil},
        ])
        lines = File.read(counter).lines
        lines.size.should eq(2)
        lines.last.should eq("namespaces 2")
      end
    end
  end

  it "splits a failed batch instead of re-running every method" do
    report_batch_cache do
      report_batch_workspace do |workspace|
        counter = File.tempname("tartan-report-runs")
        lake = report_batch_selective_lake(counter, "label7")
        source = String.build do |io|
          8.times { |index| io << "def label" << index << " : String\n  \"x\"\nend\n\n" }
        end

        outcome = Tartan::Verify.source(source, "sample.cr", lake: lake, workspace: workspace)

        outcome.entries.count { |entry| entry.report.verdict == Tartan::Diagnostics::Verdict::Proven }.should eq(7)
        outcome.entries.count { |entry| entry.report.verdict == Tartan::Diagnostics::Verdict::Cutoff }.should eq(1)
        File.read(counter).lines.size.should eq(7)
      end
    end
  end
end

describe Tartan::Verify do
  it "settles a tautological method as a cutoff before the emitter can reject it" do
    hypothesis = Tartan::IR::Hypothesis.new(
      "ruby",
      "helper",
      "helper -> Tartan.Ty.stringTy",
      %(Tartan.CallTyping "helper" (Tartan.Ty.stringTy)),
    )
    method = Tartan::IR::Method.new(
      "label",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::StringTy.new,
      Tartan::IR::Literal.new(1),
      hypotheses: [hypothesis],
    )

    report = Tartan::Verify.method_report(method, "lake-does-not-exist", ".")

    report.verdict.should eq(Tartan::Diagnostics::Verdict::Cutoff)
    report.diagnostics.map(&.code).should eq(["tartan.tautological_premises"])
  end
end
