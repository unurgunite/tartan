require "../spec_helper"
require "file_utils"

private def lake_available? : Bool
  !Process.find_executable("lake").nil?
end

private def corpus_outcomes
  Tartan::Corpus.run(Tartan::CLI::DEFAULT_CORPUS_DIR)
end

private def run_corpus_cli(args : Array(String)) : Tuple(Int32, String, String)
  output_io = IO::Memory.new
  error_io = IO::Memory.new
  code = Tartan::CLI.run(["corpus"] + args, output_io, error_io)
  {code, output_io.to_s, error_io.to_s}
end

describe "tartan corpus" do
  it "matches every expectation in the corpus" do
    pending!("lake is not on PATH") unless lake_available?
    outcomes = corpus_outcomes
    outcomes.should_not be_empty
    mismatched = outcomes.reject(&.ok?).map(&.to_s)
    mismatched.should eq([] of String)
  end

  it "never proves a file whose contract is violated" do
    pending!("lake is not on PATH") unless lake_available?
    unproven = corpus_outcomes.select { |outcome| outcome.expected == "unproven" }
    unproven.should_not be_empty
    unproven.each(&.observed.should_not(eq("proven")))
  end

  it "runs the default corpus from the command line" do
    pending!("lake is not on PATH") unless lake_available?
    code, output, _error = run_corpus_cli([] of String)

    code.should eq(0)
    output.should contain("corpus files match")
  end

  it "prints usage for --help" do
    code, output, _error = run_corpus_cli(["--help"])

    code.should eq(0)
    output.should contain("Usage: tartan corpus")
  end

  it "prints the outcomes as json" do
    dir = File.join(Dir.tempdir, "tartan-corpus-json-#{Process.pid}-#{Random.rand(1_000_000)}")
    bin = File.join(dir, "bin")
    file = File.join(dir, "sample.cr")
    Dir.mkdir_p(bin)
    File.write(file, "# expect: proven\ndef ok : Int32\n  1 + 2\nend\n")
    lake = File.join(bin, "lake")
    File.write(lake, "#!/bin/sh\nexit 0\n")
    File.chmod(lake, 0o755)
    original = ENV["PATH"]?
    ENV["PATH"] = "#{bin}:#{original}"
    begin
      code, output, error = run_corpus_cli([dir, "--format", "json"])

      code.should eq(0)
      error.should be_empty
      payload = JSON.parse(output)
      payload["version"].as_i.should eq(1)
      payload["total"].as_i.should eq(1)
      payload["matched"].as_i.should eq(1)
      payload["files"].as_a.first["observed"].as_s.should eq("proven")
    ensure
      if original
        ENV["PATH"] = original
      else
        ENV.delete("PATH")
      end
      FileUtils.rm_rf(dir)
    end
  end

  it "rejects an unknown format" do
    code, _output, error = run_corpus_cli(["--format", "yaml"])

    code.should eq(2)
    error.should contain("unknown format yaml")
  end
end
