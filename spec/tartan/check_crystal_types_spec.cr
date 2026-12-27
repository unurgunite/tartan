require "../spec_helper"

private CHECK_CRYSTAL_TYPES_SCRIPT = File.expand_path("../../scripts/check_crystal_types.rb", __DIR__)
private CRYSTAL_TYPES_BASELINE     = File.expand_path("../../scripts/crystal_types.json", __DIR__)

private def check_crystal_types_run(arguments : Array(String)) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [CHECK_CRYSTAL_TYPES_SCRIPT, *arguments], output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

describe "scripts/check_crystal_types.rb" do
  it "passes its self-test" do
    code, text = check_crystal_types_run(["--self-test"])
    code.should eq(0)
    text.should contain("crystal_types self-test: normalization and drift checks caught")
  end

  it "rejects an unknown option" do
    code, text = check_crystal_types_run(["--nope"])
    code.should eq(2)
    text.should contain("--nope")
  end

  it "pins the compared positions and the absence of compiler surprises in the baseline" do
    baseline = JSON.parse(File.read(CRYSTAL_TYPES_BASELINE))
    baseline["schema_version"].should eq(1)
    baseline["files"].should eq(48)
    baseline["methods"].should eq(173)
    baseline["positions"].should eq(22)
    baseline["matches"].should eq(14)
    baseline["frontend_gaps"].should eq(7)
    baseline["compiler_surprises"].should eq(0)
    baseline["limits"].should eq(1)
    cases = baseline["limit_cases"].as_a
    cases.size.should eq(1)
    cases.first["file"].as_s.should eq("crystal-corpus/shards-0.19.0/src/dependency.cr")
  end
end
