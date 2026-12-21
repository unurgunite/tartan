require "../spec_helper"
require "file_utils"

private CRUBY_CORPUS_SCRIPT = File.expand_path("../../scripts/check_cruby_corpus.rb", __DIR__)

private def cruby_corpus_run(arguments : Array(String), env : Hash(String, String) = {} of String => String) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [CRUBY_CORPUS_SCRIPT, *arguments], env: env, output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

private def with_cruby_corpus(&)
  dir = File.join(Dir.tempdir, "tartan-cruby-corpus-#{Process.pid}-#{Random.rand(1_000_000)}")
  FileUtils.mkdir_p(File.join(dir, "lib"))
  File.write(File.join(dir, "lib", "sample.rb"),
    "module Sample\n  def self.value\n    1\n  end\nend\n")
  yield dir
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

describe "scripts/check_cruby_corpus.rb" do
  it "refuses to run without the tartan binary" do
    code, text = cruby_corpus_run(
      ["--corpus", "/nonexistent/tartan-cruby-corpus"],
      {"TARTAN_BIN" => "/nonexistent/tartan"}
    )
    code.should eq(2)
    text.should contain("tartan binary not found")
  end

  it "reports a missing corpus instead of inventing one" do
    code, text = cruby_corpus_run(["--corpus", "/nonexistent/tartan-cruby-corpus"])
    code.should eq(2)
    text.should contain("no CRuby tree at")
  end

  it "agrees with CRuby on a proven method" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")

    with_cruby_corpus do |dir|
      code, text = cruby_corpus_run(["--corpus", dir, "--limit", "1"])
      code.should eq(0)
      text.should contain("agreement=1")
      text.should contain("disagreement=0")
    end
  end
end
