require "../spec_helper"

private def with_premises_source(source : String, &)
  dir = File.join(Dir.tempdir, "tartan-premises-cli-#{Process.pid}-#{Random.rand(1_000_000)}")
  path = File.join(dir, "sample.rb")
  Dir.mkdir(dir)
  File.write(path, source)
  yield path
ensure
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

private def run_premises_cli(args : Array(String)) : Tuple(Int32, String, String)
  output_io = IO::Memory.new
  error_io = IO::Memory.new
  code = Tartan::CLI.run(["premises"] + args, output_io, error_io)
  {code, output_io.to_s, error_io.to_s}
end

private def premises_ruby_available? : Bool
  !Process.find_executable("ruby").nil?
end

PREMISES_CONSTANT_SOURCE = <<-RUBY
  class Calc
    MAX_SIZE = 10

    def max
      MAX_SIZE
    end
  end
  RUBY

describe "tartan premises" do
  it "checks an open constant premise against the running program" do
    pending! "ruby is not on PATH" unless premises_ruby_available?
    with_premises_source(PREMISES_CONSTANT_SOURCE) do |path|
      code, output, error = run_premises_cli([path])

      code.should eq(0)
      error.should be_empty
      output.should contain("Calc::MAX_SIZE")
      output.should contain("Tartan.Ty.intTy")
      output.should contain("held (Integer)")
      output.should contain("value=10")
      output.should contain("1 premises: 1 held")
    end
  end

  it "reports the same check as json" do
    pending! "ruby is not on PATH" unless premises_ruby_available?
    with_premises_source(PREMISES_CONSTANT_SOURCE) do |path|
      code, output, _error = run_premises_cli([path, "--format", "json"])

      code.should eq(0)
      payload = JSON.parse(output)
      payload["violated"].as_i.should eq(0)
      payload["premises"].as_a.first["name"].as_s.should eq("Calc::MAX_SIZE")
      payload["premises"].as_a.first["state"].as_s.should eq("held")
      payload["premises"].as_a.first["runtime_reads"].as_s.should eq("10")
    end
  end

  it "has nothing to check when the file leaves no premise open" do
    with_premises_source("class Calc\n  def max\n    1\n  end\nend") do |path|
      code, output, _error = run_premises_cli([path])

      code.should eq(0)
      output.should contain("no open premises")
    end
  end

  # A consumer reading the JSON stream should not have to parse prose to learn
  # there was nothing to check.
  it "answers an empty JSON report when there is nothing to check" do
    with_premises_source("class Calc\n  def max\n    1\n  end\nend") do |path|
      code, output, _error = run_premises_cli([path, "--format", "json"])

      code.should eq(0)
      JSON.parse(output).should eq(JSON.parse(%({"version":1,"file":#{path.inspect},"violated":0,"premises":[]})))
    end
  end

  it "writes a SARIF log" do
    pending! "ruby is not on PATH" unless premises_ruby_available?
    with_premises_source(PREMISES_CONSTANT_SOURCE) do |path|
      code, output, error = run_premises_cli([path, "--format", "sarif"])

      code.should eq(0)
      error.should be_empty
      document = JSON.parse(output)
      document["version"].as_s.should eq("2.1.0")
      run = document["runs"].as_a.first
      run["results"].as_a.should be_empty
      run["properties"]["file"].as_s.should eq(path)
    end
  end

  it "refuses an unknown format" do
    with_premises_source(PREMISES_CONSTANT_SOURCE) do |path|
      code, _output, error = run_premises_cli([path, "--format", "yaml"])

      code.should eq(2)
      error.should contain("unknown format yaml")
    end
  end

  it "refuses a missing input path" do
    code, _output, error = run_premises_cli([] of String)

    code.should eq(2)
    error.should contain("missing input path")
  end

  it "refuses a timeout that is not a number" do
    with_premises_source(PREMISES_CONSTANT_SOURCE) do |path|
      code, _output, error = run_premises_cli([path, "--timeout", "soon"])

      code.should eq(2)
      error.should contain("--timeout requires a number")
    end
  end
end
