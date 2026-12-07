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

private def run_coverage_cli(args : Array(String)) : Tuple(Int32, String, String)
  output_io = IO::Memory.new
  error_io = IO::Memory.new
  code = Tartan::CLI.run(["coverage"] + args, output_io, error_io)
  {code, output_io.to_s, error_io.to_s}
end

describe "tartan coverage" do
  it "prints a text report and exits zero" do
    with_coverage_source("def ok : Int32\n  1 + 2\nend\ndef f(x) : Int32\n  x\nend") do |path|
      code, output, error = run_coverage_cli([path])

      code.should eq(0)
      error.should be_empty
      output.should contain("total methods")
      output.should contain("cutoff.missing_contract")
    end
  end

  it "prints a json report" do
    with_coverage_source("def f(x) : Int32\n  x\nend") do |path|
      code, output, _error = run_coverage_cli([path, "--format", "json"])

      code.should eq(0)
      output.should contain(%("version":2))
      output.should contain(%("cutoff.missing_contract":1))
    end
  end

  it "reports a missing input path" do
    code, _output, error = run_coverage_cli([] of String)

    code.should eq(2)
    error.should contain("missing input path")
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

  it "prints usage for --help" do
    code, output, _error = run_coverage_cli(["--help"])

    code.should eq(0)
    output.should contain("Usage: tartan coverage")
  end
end
