require "../spec_helper"
require "file_utils"

private CRUBY_CORPUS_SCRIPT   = File.expand_path("../../scripts/check_cruby_corpus.rb", __DIR__)
private CRUBY_CORPUS_BASELINE = File.expand_path("../../scripts/cruby_corpus.txt", __DIR__)
private CRUBY_CORPUS_HELD     = File.expand_path("../../scripts/held_verdicts.txt", __DIR__)
private CRUBY_CORPUS_HOLES    = File.expand_path("../../scripts/known_holes.txt", __DIR__)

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

  it "keeps the baseline and the verdict registries exact" do
    baseline = File.read(CRUBY_CORPUS_BASELINE)
    baseline.should_not contain("unsupported_tolerance")
    rows = baseline.lines.map(&.strip).reject(&.empty?).reject(&.starts_with?('#')).map(&.split('\t'))
    values = rows.to_h { |cells| {cells[0], cells[1].to_i} }
    reasons = values.select { |name, _| name.starts_with?("unsupported_") && name != "unsupported" }
    reasons.values.sum.should eq(values["unsupported"])

    held = File.read(CRUBY_CORPUS_HELD).lines.map(&.strip).reject(&.empty?).reject(&.starts_with?('#'))
    held.each(&.split('\t')[2].should(eq("proven")))
    held.size.should be > 0

    holes = File.read(CRUBY_CORPUS_HOLES).lines.map(&.strip).reject(&.empty?)
    count = holes.find!(&.starts_with?("holes\t")).split('\t')[1].to_i
    count.should eq(holes.count { |line| !line.starts_with?('#') && !line.starts_with?("holes\t") })
  end

  it "self-tests the held verdicts and the known holes" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")

    with_cruby_corpus do |dir|
      code, text = cruby_corpus_run(["--corpus", dir, "--limit", "1", "--self-test"])
      code.should eq(0)
      text.should contain("disagreement caught")
      text.should contain("held verdicts and known holes caught their mutations")
    end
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
