require "../spec_helper"

private def verify_method_payload(
  return_type : Tartan::IR::Type,
  body : Tartan::IR::Expr,
  span : Tartan::IR::SourceSpan? = nil,
) : String
  method = Tartan::IR::Method.new(
    "verify_me",
    [] of Tartan::IR::Parameter,
    return_type,
    body,
    nil,
    span,
  )
  Tartan::IR::Serializer.dump_method(method)
end

private def verify_payload_with_premise : String
  hypothesis = Tartan::IR::Hypothesis.new(
    "crystal",
    "String#frobnicate",
    "String#frobnicate -> Tartan.Ty.top",
    %(Tartan.CallTyping "String#frobnicate" Tartan.Ty.top),
  )
  method = Tartan::IR::Method.new(
    "verify_me",
    [] of Tartan::IR::Parameter,
    Tartan::IR::Type::IntTy.new,
    Tartan::IR::Literal.new(1),
    nil,
    nil,
    [hypothesis],
  )
  Tartan::IR::Serializer.dump_method(method)
end

private def with_fake_lake(script : String, &)
  dir = File.join(Dir.tempdir, "tartan-verify-#{Process.pid}-#{Random.rand(1_000_000)}")
  lake = File.join(dir, "lake")
  original = ENV["PATH"]?
  Dir.mkdir(dir)
  File.write(lake, script)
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

private def with_tartan_path(path : String, &)
  original = ENV["PATH"]?
  ENV["PATH"] = path
  yield
ensure
  if original
    ENV["PATH"] = original
  else
    ENV.delete("PATH")
  end
end

private def run_verify_cli(
  payload : String,
  format : String = "json",
  flags : Array(String) = [] of String,
) : {Int32, String, String}
  output = IO::Memory.new
  error = IO::Memory.new
  File.tempfile("tartan-verify", ".json") do |file|
    file.print payload
    file.flush
    code = Tartan::CLI.run(["verify", file.path, "--format", format] + flags, output, error)
    return {code, output.to_s, error.to_s}
  end
  {2, "", ""}
end

describe Tartan::CLI do
  it "prints verify help" do
    output = IO::Memory.new
    code = Tartan::CLI.run(["verify", "--help"], output, output)

    code.should eq(0)
    output.to_s.should contain("Usage: tartan verify")
  end

  it "requires an input path" do
    error = IO::Memory.new
    code = Tartan::CLI.run(["verify"], IO::Memory.new, error)

    code.should eq(2)
    error.to_s.should contain("missing input path")
  end

  it "rejects an unknown format" do
    error = IO::Memory.new
    code = Tartan::CLI.run(["verify", "method.json", "--format", "yaml"], IO::Memory.new, error)

    code.should eq(2)
    error.to_s.should contain("unknown format yaml")
  end

  it "rejects an unknown option" do
    error = IO::Memory.new
    code = Tartan::CLI.run(["verify", "--bogus"], IO::Memory.new, error)

    code.should eq(2)
    error.to_s.should contain("unknown option --bogus")
  end

  it "rejects a second input path" do
    error = IO::Memory.new
    code = Tartan::CLI.run(["verify", "a.json", "b.json"], IO::Memory.new, error)

    code.should eq(2)
    error.to_s.should contain("expected one input path")
  end

  it "reports invalid method JSON" do
    code, output, _error = run_verify_cli("{")

    code.should eq(2)
    output.should contain(%("code":"tartan.parse_error"))
  end

  it "reports unsupported subtyping" do
    declared = Tartan::IR::Type::Nominal.new("Foo", [] of Tartan::IR::Type)
    payload = verify_method_payload(declared, Tartan::IR::Literal.new(1))
    code, output, _error = run_verify_cli(payload)

    code.should eq(2)
    output.should contain(%("code":"tartan.unsupported_subtyping"))
  end

  it "reports two different primitive types as refuted" do
    payload = verify_method_payload(Tartan::IR::Type::StringTy.new, Tartan::IR::Literal.new(1))
    code, output, _error = run_verify_cli(payload)

    code.should eq(1)
    output.should contain(%("verdict":"refuted"))
    output.should contain(%("code":"tartan.refuted_obligation"))
  end

  it "writes a SARIF log for a refuted payload" do
    payload = verify_method_payload(Tartan::IR::Type::StringTy.new, Tartan::IR::Literal.new(1))
    code, output, _error = run_verify_cli(payload, format: "sarif")

    code.should eq(1)
    document = JSON.parse(output)
    document["version"].as_s.should eq("2.1.0")
    run = document["runs"].as_a.first
    result = run["results"].as_a.first
    result["ruleId"].as_s.should eq("tartan.refuted_obligation")
    result["level"].as_s.should eq("error")
    run["properties"]["verdict"].as_s.should eq("refuted")
  end

  it "reports a missing Lean toolchain" do
    payload = verify_method_payload(Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
    code = 0
    output = IO::Memory.new
    with_tartan_path("") do
      File.tempfile("tartan-verify", ".json") do |file|
        file.print payload
        file.flush
        code = Tartan::CLI.run(["verify", file.path, "--format", "json"], output, IO::Memory.new)
      end
    end

    code.should eq(2)
    output.to_s.should contain(%("code":"tartan.toolchain_error"))
  end

  it "returns success when Lean accepts the module" do
    payload = verify_method_payload(Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
    code = 0
    output = IO::Memory.new
    with_fake_lake("#!/bin/sh\nexit 0\n") do
      File.tempfile("tartan-verify", ".json") do |file|
        file.print payload
        file.flush
        code = Tartan::CLI.run(["verify", file.path, "--format", "json"], output, IO::Memory.new)
      end
    end

    code.should eq(0)
    output.to_s.should eq(%({"version":3,"verdict":"proven","diagnostics":[],"hypotheses":[],"assumptions":[]}\n))
  end

  it "marks a method observed from a runtime report" do
    payload = verify_method_payload(Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
    report = File.join(Dir.tempdir, "tartan-runtime-report-#{Process.pid}-#{Random.rand(1_000_000)}.json")
    File.write(report, %({"schema_version":1,"methods":[{"symbol":"verify_me","calls":2}]}))
    begin
      with_fake_lake("#!/bin/sh\nexit 0\n") do
        code, output, _error = run_verify_cli(payload, format: "json", flags: ["--runtime-report", report])
        code.should eq(0)
        output.should contain(%("observed":true))
      end
      with_fake_lake("#!/bin/sh\nexit 0\n") do
        code, output, _error = run_verify_cli(payload, format: "text", flags: ["--runtime-report", report])
        code.should eq(0)
        output.should contain("Observed in tests: yes")
      end
    ensure
      File.delete(report) if File.exists?(report)
    end
  end

  it "marks an unobserved method when the runtime report omits it" do
    payload = verify_method_payload(Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
    report = File.join(Dir.tempdir, "tartan-runtime-report-#{Process.pid}-#{Random.rand(1_000_000)}.json")
    File.write(report, %({"schema_version":1,"methods":[{"symbol":"Other#run","calls":3}]}))
    begin
      with_fake_lake("#!/bin/sh\nexit 0\n") do
        code, output, _error = run_verify_cli(payload, format: "json", flags: ["--runtime-report", report])
        code.should eq(0)
        output.should contain(%("observed":false))
      end
    ensure
      File.delete(report) if File.exists?(report)
    end
  end

  it "rejects a missing runtime report" do
    payload = verify_method_payload(Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
    code, _output, error = run_verify_cli(payload, format: "json", flags: ["--runtime-report", "/nonexistent/tartan-runtime-report.json"])
    code.should eq(2)
    error.should contain("cannot read runtime report")
  end

  it "reports a rejected module as a limit and maps the source span" do
    span = Tartan::IR::SourceSpan.new("src/example.cr", 10, 2, 10, 8)
    payload = verify_method_payload(Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1), span)
    script = "#!/bin/sh\nprintf '%s\\n' 'generated.lean:3:0: error: unsolved goals' 'x : Tartan.Ty' '⊢ Tartan.Subtype x Tartan.Ty.stringTy'\nexit 1\n"
    code = 0
    output = IO::Memory.new
    with_fake_lake(script) do
      File.tempfile("tartan-verify", ".json") do |file|
        file.print payload
        file.flush
        code = Tartan::CLI.run(["verify", file.path, "--format", "json"], output, IO::Memory.new)
      end
    end

    code.should eq(2)
    output.to_s.should contain(%("code":"tartan.search_limit_exceeded"))
    output.to_s.should contain(%("code":"lean.unsolved_goals"))
    output.to_s.should contain(%("file":"src/example.cr"))
    output.to_s.should contain(%("line":10))
  end

  it "renders text diagnostics" do
    payload = verify_method_payload(Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
    script = "#!/bin/sh\nprintf '%s\\n' 'generated.lean:3:0: error: unsolved goals' '⊢ False'\nexit 1\n"
    code = 0
    output = IO::Memory.new
    with_fake_lake(script) do
      File.tempfile("tartan-verify", ".json") do |file|
        file.print payload
        file.flush
        code = Tartan::CLI.run(["verify", file.path, "--format", "text"], output, IO::Memory.new)
      end
    end

    code.should eq(2)
    output.to_s.should contain("error [tartan.search_limit_exceeded]")
    output.to_s.should contain("error [lean.unsolved_goals] unsolved goals")
  end
  it "folds one repeated header into a single diagnostic and keeps warnings apart" do
    payload = verify_method_payload(Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
    script = "#!/bin/sh\nprintf '%s\\n' 'generated.lean:4:18: error: Tactic `apply` failed' '  case left' '⊢ A' 'generated.lean:4:18: error: Tactic `apply` failed' '  case right' '⊢ B' 'generated.lean:2:0: warning: Variable name `x` is not explicitly referenced.'\nexit 1\n"
    output = IO::Memory.new
    code = 0
    with_fake_lake(script) do
      File.tempfile("tartan-verify", ".json") do |file|
        file.print payload
        file.flush
        code = Tartan::CLI.run(["verify", file.path, "--format", "json"], output, IO::Memory.new)
      end
    end
    report = output.to_s

    code.should eq(2)
    report.scan(%("code":"lean.tactic_error")).size.should eq(1)
    report.scan(%("code":"lean.warning")).size.should eq(1)
    report.should contain("case left")
    report.should contain("case right")
  end

  it "keeps different messages at one generated position" do
    payload = verify_method_payload(Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
    script = "#!/bin/sh\nprintf '%s\\n' 'generated.lean:4:18: error: Type mismatch' 'generated.lean:4:18: error: Tactic `apply` failed'\nexit 1\n"
    output = IO::Memory.new
    code = 0
    with_fake_lake(script) do
      File.tempfile("tartan-verify", ".json") do |file|
        file.print payload
        file.flush
        code = Tartan::CLI.run(["verify", file.path, "--format", "json"], output, IO::Memory.new)
      end
    end
    report = output.to_s

    code.should eq(2)
    report.scan(%("code":"lean.type_mismatch")).size.should eq(1)
    report.scan(%("code":"lean.tactic_error")).size.should eq(1)
  end

  it "reports a conditional verdict for open premises" do
    payload = verify_payload_with_premise
    with_fake_lake("#!/bin/sh\nexit 0\n") do
      code, output, _error = run_verify_cli(payload)

      code.should eq(0)
      output.should contain(%("verdict":"conditional"))
      output.should contain("hyp:sha256:")
    end
  end

  it "exits 3 for open premises under --strict" do
    payload = verify_payload_with_premise
    with_fake_lake("#!/bin/sh\nexit 0\n") do
      code, _output, _error = run_verify_cli(payload, flags: ["--strict"])

      code.should eq(3)
    end
  end

  it "exits 3 when the premise count exceeds --max-hypotheses" do
    payload = verify_payload_with_premise
    with_fake_lake("#!/bin/sh\nexit 0\n") do
      code, _output, _error = run_verify_cli(payload, flags: ["--max-hypotheses", "0"])

      code.should eq(3)
    end
  end

  it "accepts a premise count within --max-hypotheses" do
    payload = verify_payload_with_premise
    with_fake_lake("#!/bin/sh\nexit 0\n") do
      code, _output, _error = run_verify_cli(payload, flags: ["--max-hypotheses", "1"])

      code.should eq(0)
    end
  end

  it "folds repeated errors that map onto one method span" do
    span = Tartan::IR::SourceSpan.new("src/example.cr", 10, 2, 10, 8)
    payload = verify_method_payload(Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1), span)
    script = "#!/bin/sh\nprintf '%s\\n' 'generated.lean:5:2: error: Type mismatch' '  Nat' 'generated.lean:6:2: error: Type mismatch' '  String'\nexit 1\n"
    output = IO::Memory.new
    with_fake_lake(script) do
      File.tempfile("tartan-verify", ".json") do |file|
        file.print payload
        file.flush
        Tartan::CLI.run(["verify", file.path, "--format", "json"], output, IO::Memory.new)
      end
    end
    report = output.to_s

    report.scan(%("code":"lean.type_mismatch")).size.should eq(1)
    report.should contain(%("file":"src/example.cr"))
  end
end

private def with_verify_source(name : String, source : String, &)
  dir = File.join(Dir.tempdir, "tartan-verify-src-#{Process.pid}-#{Random.rand(1_000_000)}")
  path = File.join(dir, name)
  Dir.mkdir(dir)
  File.write(path, source)
  yield path
ensure
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

private def run_verify_path(path : String, format : String = "json") : {Int32, String, String}
  output = IO::Memory.new
  error = IO::Memory.new
  code = Tartan::CLI.run(["verify", path, "--format", format], output, error)
  {code, output.to_s, error.to_s}
end

describe "tartan verify on a source file" do
  it "verifies every method of a Crystal file" do
    source = "def one : Int32\n  1 + 2\nend\n\ndef two : Int32\n  3 + 4\nend\n"
    with_fake_lake("#!/bin/sh\nexit 0\n") do
      with_verify_source("sample.cr", source) do |path|
        code, output, _error = run_verify_path(path, "text")

        code.should eq(0)
        output.should contain("one:")
        output.should contain("two:")
        output.should contain("Verdict: proven.")
      end
    end
  end

  # Cutoffs are diagnostics, so they belong on the error stream where the JSON
  # stream stays parseable and the label names the command that ran.
  it "translates a Ruby file and reports its cutoffs without a toolchain" do
    source = "def split_up\n  first, *rest = 1, 2\nend\n"
    with_fake_lake("#!/bin/sh\nexit 0\n") do
      with_verify_source("sample.rb", source) do |path|
        code, output, error = run_verify_path(path)

        code.should eq(2)
        error.should contain("tartan verify: cutoff.unsupported_syntax")
        error.should contain("split_up")
        error.should contain("hint:")
        output.should_not contain("cutoff.")
      end
    end
  end

  it "puts the cutoffs of a source file into the SARIF log" do
    source = "def split_up\n  first, *rest = 1, 2\nend\n"
    with_fake_lake("#!/bin/sh\nexit 0\n") do
      with_verify_source("sample.rb", source) do |path|
        code, output, error = run_verify_path(path, "sarif")

        code.should eq(2)
        error.should be_empty
        run = JSON.parse(output)["runs"].as_a.first
        cutoffs = run["results"].as_a.select(&.["ruleId"].as_s.starts_with?("cutoff."))
        cutoffs.size.should eq(1)
        cutoffs.first["properties"]["hint"].as_s.should_not be_empty
        run["properties"]["exit_code"].as_s.should eq("2")
      end
    end
  end
end

private def run_verify_declared(
  path : String,
  declarations : String,
  input : IO = IO::Memory.new,
) : {Int32, String, String}
  output = IO::Memory.new
  error = IO::Memory.new
  code = Tartan::CLI.run(
    ["verify", path, "--declarations", declarations, "--format", "json"], output, error, input)
  {code, output.to_s, error.to_s}
end

private def with_declaration_file(entries : String, &)
  dir = File.join(Dir.tempdir, "tartan-decl-#{Process.pid}-#{Random.rand(1_000_000)}")
  path = File.join(dir, "signatures.json")
  Dir.mkdir(dir)
  File.write(path, %({"schema_version":1,"source":"rbs","methods":[#{entries}]}))
  yield path
ensure
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

describe "tartan verify --declarations" do
  source = "class Calc\n  def wrong(value)\n    value + 1\n  end\nend"
  entries = <<-JSON
    {"owner":"Calc","method":"wrong",
     "params":[{"name":"value","type":"Int","kind":"required"}],"return_type":"String"}
    JSON

  # No toolchain: the declared type is String and the body is Int, which is a
  # refutation TARTAN can state on its own.
  it "reports a declared-versus-inferred mismatch as a refutation" do
    with_verify_source("calc.rb", source) do |path|
      with_declaration_file(entries) do |declarations|
        code, output, _error = run_verify_declared(path, declarations)

        code.should eq(1)
        output.should contain(%("verdict":"refuted"))
        output.should contain("tartan.refuted_obligation")
        output.should contain("is not below")
      end
    end
  end

  # An obligation the emitter cannot write a proof for is a limit of that one
  # method.  It used to end the run, so a file whose first method hit it reported
  # a single verdict and the rest were never looked at.
  it "reports every method when one of them cannot be emitted" do
    limit_body = "class Calc\n  def flag(value)\n    value.frobnicate.other\n  end\n\n  def ok(value)\n    1\n  end\nend"
    # These two names must not be `source` or `entries`: a block assignment to a
    # variable of the enclosing scope overwrites it, and the examples below would
    # then run against this document.
    limit_entries = <<-JSON
      {"owner":"Calc","method":"flag",
       "params":[{"name":"value","type":"untyped","kind":"required"}],"return_type":"Bool"},
      {"owner":"Calc","method":"ok",
       "params":[{"name":"value","type":"untyped","kind":"required"}],"return_type":"Int"}
      JSON

    with_verify_source("calc.rb", limit_body) do |path|
      with_declaration_file(limit_entries) do |declarations|
        with_tartan_path("") do
          code, output, _error = run_verify_declared(path, declarations)
          reports = output.lines

          code.should eq(2)
          reports.size.should eq(2)
          reports[0].should contain("tartan.unsupported_subtyping")
          reports[1].should contain("tartan.toolchain_error")
        end
      end
    end
  end

  # A producer can pipe the document in, so the producer does not need a file
  # on disk and neither does the caller.
  it "reads the declarations document from stdin" do
    with_verify_source("calc.rb", source) do |path|
      document = %({"schema_version":1,"source":"rbs","methods":[#{entries}]})
      code, output, _error = run_verify_declared(path, "-", IO::Memory.new(document))

      code.should eq(1)
      output.should contain(%("verdict":"refuted"))
      output.should contain("is not below")
    end
  end

  it "puts unused declarations in the report and stays quiet about other files" do
    entries_with_other = <<-JSON
      #{entries},
      {"owner":"Other","method":"ghost","params":[],"return_type":"String"}
      JSON
    with_verify_source("calc.rb", source) do |path|
      with_declaration_file(entries_with_other) do |declarations|
        code, output, error = run_verify_declared(path, declarations)

        code.should eq(1)
        output.should contain(%("declarations":{"unused":1,"missing":[],"declined":[]}))
        error.should_not contain("Other#ghost")
        error.should_not contain("was not used")
      end
    end
  end

  it "reports a declaration whose method is absent from the file" do
    with_verify_source("empty.rb", "class Calc\nend\n") do |path|
      with_declaration_file(%({"owner":"Calc","method":"missing","params":[],"return_type":"Int"})) do |declarations|
        code, output, error = run_verify_declared(path, declarations)

        code.should eq(0)
        output.should contain("tartan.declaration_missing")
        output.should contain(%("missing":["Calc#missing"]))
        error.should contain("declaration for Calc#missing has no method")
      end
    end
  end

  # Without a declaration the goal is the type inferred from the body, which for
  # a method whose body the frontend cannot type is `Top`.  `Subtype x top` holds
  # however wrong the method is, so it is reported as a cutoff rather than a
  # proof: the old answer, "proven", was coverage of nothing.
  it "reports a goal of Top as a cutoff when the body type says nothing" do
    with_fake_lake("#!/bin/sh\nexit 0\n") do
      with_verify_source("calc.rb", source) do |path|
        code, output, _error = run_verify_path(path)

        code.should eq(2)
        output.should contain(%("verdict":"cutoff"))
        output.should contain("tartan.vacuous_goal")
      end
    end
  end
end
