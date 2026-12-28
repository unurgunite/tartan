require "../spec_helper"

private CHECK_CORE_DRIFT_SCRIPT = File.expand_path("../../scripts/check_core_drift.rb", __DIR__)
private CORE_DRIFT_BASELINE     = File.expand_path("../../scripts/core_drift.json", __DIR__)

private def check_core_drift_run(arguments : Array(String)) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [CHECK_CORE_DRIFT_SCRIPT, *arguments], output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

describe "scripts/check_core_drift.rb" do
  it "passes its self-test" do
    code, text = check_core_drift_run(["--self-test"])
    code.should eq(0)
    text.should contain("core_drift self-test: substituted type, aliases, overrides, checked drop and drift rise caught")
  end

  it "rejects an unknown option" do
    code, text = check_core_drift_run(["--nope"])
    code.should eq(2)
    text.should contain("unknown option --nope")
  end

  it "keeps the pinned rbs version and zero drift in the baseline" do
    baseline = JSON.parse(File.read(CORE_DRIFT_BASELINE))
    baseline["schema_version"].should eq(1)
    baseline["gem"].should eq("rbs")
    baseline["version"].should eq("4.3.0")
    baseline["signatures_converted"].should eq(1582)
    baseline["signatures_checked"].should eq(982)
    baseline["limitations"].should eq(11)
    baseline["drift"].should eq(0)
    baseline["drift_cases"].as_a.should be_empty
  end
end
