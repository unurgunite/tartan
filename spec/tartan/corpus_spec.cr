require "../spec_helper"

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
end
