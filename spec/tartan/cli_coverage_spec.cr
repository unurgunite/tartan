require "../spec_helper"

private def with_coverage_source(source : String, &)
  dir = File.join(Dir.tempdir, "tartan-coverage-#{Process.pid}-#{Random.rand(1_000_000)}")
  path = File.join(dir, "sample.cr")
  Dir.mkdir(dir)
  File.write(path, source)
  yield path
ensure
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

# A stand-in for `lake` so the coverage specs never need a Lean toolchain.
private def with_fake_lake(code : Int32, &)
  dir = File.join(Dir.tempdir, "tartan-lake-#{Process.pid}-#{Random.rand(1_000_000)}")
  Dir.mkdir(dir)
  path = File.join(dir, "lake")
  File.write(path, "#!/bin/sh\nexit #{code}\n")
  File.chmod(path, 0o755)
  original = ENV["PATH"]?
  ENV["PATH"] = "#{dir}:#{original}"
  yield
ensure
  if original
    ENV["PATH"] = original
  else
    ENV.delete("PATH")
  end
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

private def run_coverage_cli(args : Array(String)) : Tuple(Int32, String, String)
  output_io = IO::Memory.new
  error_io = IO::Memory.new
  code = Tartan::CLI.run(["coverage"] + args, output_io, error_io)
  {code, output_io.to_s, error_io.to_s}
end

describe "tartan coverage" do
  it "prints a text report and exits zero" do
    with_coverage_source("def ok : Int32\n  1 + 2\nend\ndef f(x) : Int32\n  x\nend") do |path|
      with_fake_lake(0) do
        code, output, error = run_coverage_cli([path])

        code.should eq(0)
        error.should be_empty
        output.should contain("proven")
        output.should contain("cutoff.missing_contract")
      end
    end
  end

  it "prints a json report" do
    with_coverage_source("def f(x) : Int32\n  x\nend") do |path|
      with_fake_lake(0) do
        code, output, _error = run_coverage_cli([path, "--format", "json"])

        code.should eq(0)
        output.should contain(%("schema_version":4))
        output.should contain(%("cutoff.missing_contract":1))
      end
    end
  end

  it "prints a SARIF log with refuted and cutoff results" do
    with_coverage_source("def ok : Int32\n  1 + 2\nend\ndef f(x) : Int32\n  x\nend") do |path|
      with_fake_lake(0) do
        code, output, _error = run_coverage_cli([path, "--format", "sarif"])

        code.should eq(0)
        document = JSON.parse(output)
        document["version"].as_s.should eq("2.1.0")
        run = document["runs"].as_a.first
        run["properties"]["schema_version"].as_s.should eq("4")
        rules = run["tool"]["driver"]["rules"].as_a.map(&.["id"].as_s)
        rules.should contain("cutoff.missing_contract")
        results = run["results"].as_a.select { |item| item["ruleId"].as_s == "cutoff.missing_contract" }
        results.should_not be_empty
        results.first["properties"]["hint"].as_s.should_not be_empty
      end
    end
  end

  it "reports a missing input path" do
    code, _output, error = run_coverage_cli([] of String)

    code.should eq(2)
    error.should contain("missing input path")
  end

  it "reports every file when one file fails to parse" do
    with_coverage_source("def ok : Int32\n  1 + 2\nend") do |good|
      bad = File.join(File.dirname(good), "broken.rb")
      File.write(bad, "class Broken\n  def x(\n    1 + 2\nend\n")
      begin
        with_fake_lake(0) do
          code, output, _error = run_coverage_cli([good, bad, "--format", "json"])

          code.should eq(0)
          payload = JSON.parse(output)
          entries = payload["methods"].as_a
          entries.size.should eq(2)
          broken = entries.find!(&.["file"].as_s.ends_with?("broken.rb"))
          broken["symbol"].as_s.should eq("<file>")
          broken["verdict"].as_s.should eq("cutoff")
          broken["cutoff_reason"].as_s.should eq("cutoff.unsupported_syntax")
          payload["summary"]["total_methods"].as_i.should eq(2)
          payload["summary"]["cutoff"].as_i.should eq(1)
        end
      ensure
        File.delete(bad) if File.exists?(bad)
      end
    end
  end

  it "rejects an unknown format" do
    with_coverage_source("def ok : Int32\n  1 + 2\nend") do |path|
      code, _output, error = run_coverage_cli([path, "--format", "xml"])

      code.should eq(2)
      error.should contain("unknown format xml")
    end
  end

  it "reports a nonexistent file as an io error" do
    code, _output, error = run_coverage_cli(["/nonexistent/tartan.cr"])

    code.should eq(2)
    error.should contain("tartan coverage:")
  end

  it "reports a missing Lean toolchain" do
    with_coverage_source("def ok : Int32\n  1 + 2\nend") do |path|
      with_fake_lake(0) do
        original = ENV["PATH"]?
        ENV["PATH"] = ""
        begin
          code, _output, error = run_coverage_cli([path])

          code.should eq(2)
          error.should contain("lake not found")
        ensure
          ENV["PATH"] = original
        end
      end
    end
  end

  it "writes the baseline it would print" do
    with_coverage_source("def ok : Int32\n  1 + 2\nend") do |path|
      baseline = File.join(Dir.tempdir, "tartan-baseline-#{Process.pid}-#{Random.rand(1_000_000)}.json")
      with_fake_lake(0) do
        code, output, _error = run_coverage_cli([path, "--write-baseline", baseline])

        code.should eq(0)
        output.should contain("Wrote coverage baseline")
        File.read(baseline).should contain(%("schema_version": 4))
      end
      File.delete(baseline) if File.exists?(baseline)
    end
  end

  it "fails with exit code 4 when the run is worse than the baseline" do
    with_coverage_source("def f(x) : Int32\n  x\nend") do |path|
      baseline = File.join(Dir.tempdir, "tartan-baseline-#{Process.pid}-#{Random.rand(1_000_000)}.json")
      entry = %({"file":"#{path}","symbol":"f","verdict":"proven","unproven_hypotheses":0,"cutoff_reason":null})
      File.write(baseline, %({"schema_version":4,"summary":{},"methods":[#{entry}]}))
      with_fake_lake(0) do
        code, _output, error = run_coverage_cli([path, "--baseline", baseline])

        code.should eq(4)
        error.should contain("regressed from proven to cutoff")
      end
      File.delete(baseline) if File.exists?(baseline)
    end
  end

  it "fails with exit code 4 when too many methods are refuted" do
    with_coverage_source("def wrong : String\n  1 + 2\nend") do |path|
      with_fake_lake(1) do
        code, _output, error = run_coverage_cli([path, "--max-refuted", "0"])

        code.should eq(4)
        error.should contain("exceed --max-refuted")
      end
    end
  end

  it "prints usage for --help" do
    code, output, _error = run_coverage_cli(["--help"])

    code.should eq(0)
    output.should contain("Usage: tartan coverage")
  end
end
