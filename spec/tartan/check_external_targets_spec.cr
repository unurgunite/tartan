require "../spec_helper"

private CHECK_EXTERNAL_TARGETS_SCRIPT = File.expand_path("../../scripts/check_external_targets.rb", __DIR__)

private def check_external_targets_run(arguments : Array(String)) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [CHECK_EXTERNAL_TARGETS_SCRIPT, *arguments], output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

describe "scripts/check_external_targets.rb" do
  it "passes its self-test" do
    code, text = check_external_targets_run(["--self-test"])
    code.should eq(0)
    text.should contain("external_targets self-test: agreement floors")
  end

  it "rejects an unknown option" do
    code, text = check_external_targets_run(["--nope"])
    code.should eq(2)
    text.should contain("unknown option --nope")
  end
end
