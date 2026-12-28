require "../spec_helper"

private RUNTIME_FIXTURE      = File.expand_path("../fixtures/runtime", __DIR__)
private RUNTIME_DECLARATIONS = File.join(RUNTIME_FIXTURE, "declarations.json")

private def with_runtime_script(body : String, &)
  dir = File.join(Dir.tempdir, "tartan-runtime-spec-#{Process.pid}-#{Random.rand(1_000_000)}")
  Dir.mkdir(dir)
  path = File.join(dir, "script.rb")
  File.write(path, "require #{File.join(RUNTIME_FIXTURE, "calc").inspect}\n#{body}\n")
  yield path
ensure
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

private def run_runtime_cli(args : Array(String)) : Tuple(Int32, String, String)
  output = IO::Memory.new
  error = IO::Memory.new
  input = IO::Memory.new
  code = Tartan::CLI.run(["runtime"] + args, output, error, input)
  {code, output.to_s, error.to_s}
end

private def runtime_script_args(script : String, extra = [] of String) : Array(String)
  ["--paths", RUNTIME_FIXTURE, "--declarations", RUNTIME_DECLARATIONS] + extra + ["--", "ruby", script]
end

describe "tartan runtime" do
  it "reports a matching call and an unobserved method" do
    with_runtime_script("Calc.new.echo(1)") do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script))

      code.should eq(0)
      output.should contain("Calc#echo [matches, calls=1]")
      output.should contain("Calc#build [unobserved, calls=0]")
    end
  end

  it "reports a parameter violation and exits one" do
    with_runtime_script("Calc.new.echo('abc')") do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script))

      code.should eq(1)
      output.should contain("Calc#echo [violated, calls=1]")
      output.should contain("String is not Tartan.Ty.intTy")
    end
  end

  it "reports narrower observations and observed-only methods" do
    with_runtime_script("c = Calc.new\nc.widened\nDynamic.new.later(1)") do |script|
      code, _output, _error = run_runtime_cli(runtime_script_args(script))

      code.should eq(0)
      json_code, json_output, _ = run_runtime_cli(runtime_script_args(script, ["--format", "json"]))
      json_code.should eq(0)
      document = JSON.parse(json_output)
      methods = document["methods"].as_a.to_h { |entry| {entry["symbol"].as_s, entry} }
      methods["Calc#widened"]["status"].as_s.should eq("narrower")
      methods["Dynamic#later"]["status"].as_s.should eq("observed_only")
      methods["Dynamic#later"]["cutoff"].as_bool.should be_true
    end
  end

  it "samples container elements and reports a counterexample" do
    with_runtime_script("Calc.new.mixed") do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script, ["--format", "json"]))

      code.should eq(1)
      document = JSON.parse(output)
      mixed = document["methods"].as_a.find!(&.["symbol"].as_s.==("Calc#mixed"))
      mixed["status"].as_s.should eq("violated")
      container = mixed["containers"].as_a.first
      container["status"].as_s.should eq("violated")
      container["detail"].as_s.should contain("element 1: Integer is not Tartan.Ty.stringTy")
      document["summary"]["violated_containers"].as_i.should eq(1)
    end
  end

  it "marks a correct container as observed_matches" do
    with_runtime_script("Calc.new.build") do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script, ["--format", "json"]))

      code.should eq(0)
      document = JSON.parse(output)
      build = document["methods"].as_a.find!(&.["symbol"].as_s.==("Calc#build"))
      container = build["containers"].as_a.first
      container["status"].as_s.should eq("observed_matches")
      container["sampled"].as_bool.should be_true
    end
  end

  it "records keyword, rest and block parameters" do
    source = "calc = Calc.new\ncalc.labeled(x: 'a')\ncalc.collect('a', 'b')\ncalc.with_block { 3 }\n"
    with_runtime_script(source) do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script, ["--format", "json"]))

      code.should eq(0)
      document = JSON.parse(output)
      labeled = document["methods"].as_a.find!(&.["symbol"].as_s.==("Calc#labeled"))
      labeled["status"].as_s.should eq("matches")
      labeled["params"]["x"]["status"].as_s.should eq("matches")
      collect = document["methods"].as_a.find!(&.["symbol"].as_s.==("Calc#collect"))
      collect["status"].as_s.should eq("matches")
      collect["params"]["items"]["observed"].as_a.should eq(["String"])
      block = document["methods"].as_a.find!(&.["symbol"].as_s.==("Calc#with_block"))
      block["status"].as_s.should eq("matches")
    end
  end

  it "enforces keyword parameters and reports a violation" do
    with_runtime_script("Calc.new.labeled(x: 3)") do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script, ["--format", "json"]))

      code.should eq(1)
      document = JSON.parse(output)
      labeled = document["methods"].as_a.find!(&.["symbol"].as_s.==("Calc#labeled"))
      labeled["status"].as_s.should eq("violated")
      labeled["violations"].as_a.first["param"].as_s.should eq("x")
    end
  end

  it "marks an empty container as unsampled" do
    with_runtime_script("Calc.new.empty") do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script, ["--format", "json"]))

      code.should eq(0)
      document = JSON.parse(output)
      empty = document["methods"].as_a.find!(&.["symbol"].as_s.==("Calc#empty"))
      empty["containers"].as_a.first["status"].as_s.should eq("unsampled")
      document["summary"]["unsampled_containers"].as_i.should eq(1)
    end
  end

  it "samples only the first K elements" do
    with_runtime_script("Calc.new.mixed") do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script, ["--samples", "1", "--format", "json"]))

      code.should eq(0)
      document = JSON.parse(output)
      mixed = document["methods"].as_a.find!(&.["symbol"].as_s.==("Calc#mixed"))
      mixed["containers"].as_a.first["status"].as_s.should eq("observed_matches")
    end
  end

  it "enforces fail-fast in the child process" do
    with_runtime_script("Calc.new.echo('abc')") do |script|
      code, output, error = run_runtime_cli(runtime_script_args(script, ["--enforce", "--fail-fast"]))

      code.should eq(1)
      output.should contain("Calc#echo [violated, calls=1]")
      error.should contain("Violation")
    end
  end

  it "enforces in report mode without failing the child command" do
    with_runtime_script("Calc.new.echo('abc')") do |script|
      code, output, error = run_runtime_cli(runtime_script_args(script, ["--enforce"]))

      code.should eq(1)
      output.should contain("Calc#echo [violated, calls=1]")
      error.should_not contain("TartanRuntime::Violation")
    end
  end

  it "reports a launch error as exit two" do
    code, _output, error = run_runtime_cli(["--", "tartan-runtime-no-such-command"])

    code.should eq(2)
    error.should contain("command not found")
  end

  it "passes its own self-test" do
    code, output, error = run_runtime_cli(["--self-test"])

    code.should eq(0)
    output.should be_empty
    error.should be_empty
  end

  it "uses the observed-method baseline as a coverage gate" do
    baseline = File.join(Dir.tempdir, "tartan-runtime-baseline-#{Process.pid}-#{Random.rand(1_000_000)}.json")
    begin
      with_runtime_script("Calc.new.echo(1)") do |script|
        code, _output, _error = run_runtime_cli(runtime_script_args(script, ["--write-baseline", baseline]))
        code.should eq(0)
      end
      with_runtime_script("nil") do |script|
        code, _output, error = run_runtime_cli(runtime_script_args(script, ["--baseline", baseline]))
        code.should eq(4)
        error.should contain("observed methods dropped")
      end
    ensure
      File.delete(baseline) if File.exists?(baseline)
    end
  end

  it "marks a custom collection unsupported instead of sampled" do
    with_runtime_script("Calc.new.custom") do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script, ["--format", "json"]))

      code.should eq(0)
      document = JSON.parse(output)
      custom = document["methods"].as_a.find!(&.["symbol"].as_s.==("Calc#custom"))
      container = custom["containers"].as_a.first
      container["status"].as_s.should eq("unsupported")
      container["detail"].as_s.should contain("custom collection")
      document["summary"]["unsupported_containers"].as_i.should eq(1)
    end
  end

  it "counts C calls when --c-calls is passed" do
    with_runtime_script("Calc.new.collect('a', 'b')") do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script, ["--c-calls", "--format", "json"]))

      code.should eq(0)
      document = JSON.parse(output)
      document["c_calls"]["Array#join"].as_i.should be >= 1
    end
  end

  it "keeps the nil path of an early return in the inferred type" do
    with_runtime_script("calc = Calc.new\ncalc.early(true)\ncalc.early(false)") do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script, ["--format", "json"]))

      code.should eq(0)
      document = JSON.parse(output)
      early = document["methods"].as_a.find!(&.["symbol"].as_s.==("Calc#early"))
      early["status"].as_s.should eq("matches")
      early["observed_returns"].as_a.should contain("NilClass")
      early["observed_returns"].as_a.should contain("Integer")
    end
  end

  it "does not record an exception exit as a nil return" do
    with_runtime_script("calc = Calc.new\nbegin\n  calc.failing\nrescue RuntimeError\nend") do |script|
      code, output, _error = run_runtime_cli(runtime_script_args(script, ["--format", "json"]))

      code.should eq(0)
      document = JSON.parse(output)
      failing = document["methods"].as_a.find!(&.["symbol"].as_s.==("Calc#failing"))
      failing["calls"].as_i.should eq(1)
      failing["observed_returns"].as_a.should be_empty
    end
  end

  it "rejects unknown options and formats" do
    code, _output, error = run_runtime_cli(["--format", "xml", "--", "ruby", "-e", "1"])
    code.should eq(2)
    error.should contain("unknown format xml")

    code, _output, error = run_runtime_cli(["--nope", "--", "ruby", "-e", "1"])
    code.should eq(2)
    error.should contain("unknown option --nope")
  end
end
