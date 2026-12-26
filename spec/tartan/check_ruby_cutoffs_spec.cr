require "../spec_helper"

private CHECK_RUBY_CUTOFFS_SCRIPT = File.expand_path("../../scripts/check_ruby_cutoffs.rb", __DIR__)
private RUBY_CUTOFFS_BASELINE     = File.expand_path("../../scripts/ruby_cutoffs.json", __DIR__)

private def check_ruby_cutoffs_run(arguments : Array(String)) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [CHECK_RUBY_CUTOFFS_SCRIPT, *arguments], output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

describe "scripts/check_ruby_cutoffs.rb" do
  it "passes its self-test" do
    code, text = check_ruby_cutoffs_run(["--self-test"])
    code.should eq(0)
    text.should contain("ruby_cutoffs self-test: grouping, baseline round trip and drift caught")
  end

  it "rejects an unknown option" do
    code, text = check_ruby_cutoffs_run(["--nope"])
    code.should eq(2)
    text.should contain("unknown option --nope")
  end

  it "keeps the pinned corpus and top construct in the baseline" do
    baseline = JSON.parse(File.read(RUBY_CUTOFFS_BASELINE))
    baseline["schema_version"].should eq(1)
    baseline["corpus"]["gems"].should eq(65)
    baseline["corpus"]["files"].should eq(4622)
    baseline["corpus"]["methods"].should eq(39909)
    baseline["corpus"]["cutoffs"].should eq(42478)
    top = baseline["constructs"].as_a.first || raise "top construct missing"
    top["label"].should eq("a call whose return type nothing declares")
    top["count"].should eq(34892)
    baseline["parse_error_files"].as_a.size.should eq(10)
  end
end
