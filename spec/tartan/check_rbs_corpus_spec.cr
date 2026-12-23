require "../spec_helper"

private RBS_CORPUS_SCRIPT = File.expand_path("../../scripts/check_rbs_corpus.rb", __DIR__)

private def rbs_corpus_run(arguments : Array(String), env : Hash(String, String) = {} of String => String) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [RBS_CORPUS_SCRIPT, *arguments], env: env, output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

describe "scripts/check_rbs_corpus.rb" do
  it "catches a converted drop, a diagnosed rise and a failure rise" do
    code, text = rbs_corpus_run(["--self-test"])
    code.should eq(0)
    text.should contain("converted drop")
    text.should contain("diagnosed rise")
    text.should contain("failure rise")
  end

  it "reports a missing tartan binary" do
    code, text = rbs_corpus_run(["--check"], {"TARTAN_BIN" => "/nonexistent/tartan"})
    code.should eq(2)
    text.should contain("tartan binary not found")
  end
end
