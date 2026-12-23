require "../spec_helper"

private CORPUS_FIXTURES_SCRIPT = File.expand_path("../../scripts/check_corpus_fixtures.rb", __DIR__)
private CORPUS_FIXTURES_BINARY = File.expand_path("../../bin/tartan", __DIR__)

private def corpus_fixtures_run(arguments : Array(String), env : Hash(String, String) = {} of String => String) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [CORPUS_FIXTURES_SCRIPT, *arguments], env: env, output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

describe "scripts/check_corpus_fixtures.rb" do
  it "refuses to run without the tartan binary" do
    code, text = corpus_fixtures_run(["--self-test"], {"TARTAN_BIN" => "/nonexistent/tartan"})
    code.should eq(2)
    text.should contain("tartan binary not found")
  end

  it "runs the recorded fixtures and catches a mismatched expectation" do
    pending!("bin/tartan is not built") unless File.exists?(CORPUS_FIXTURES_BINARY)
    pending!("lake is not on PATH") unless Process.find_executable("lake")

    code, text = corpus_fixtures_run(["--self-test"], {"TARTAN_BIN" => CORPUS_FIXTURES_BINARY})
    code.should eq(0)
    text.should contain("mismatched expectation caught")
    text.should contain("mismatch=0")
  end

  it "classifies a wrong expectation fixture as a mismatch" do
    pending!("bin/tartan is not built") unless File.exists?(CORPUS_FIXTURES_BINARY)
    pending!("lake is not on PATH") unless Process.find_executable("lake")

    code, text = corpus_fixtures_run(
      ["--manifest", "spec/fixtures/cruby_corpus/mismatch_expectation.txt"],
      {"TARTAN_BIN" => CORPUS_FIXTURES_BINARY}
    )
    code.should eq(1)
    text.should contain("mismatch=1")
    text.should contain("return type is")
  end
end
