require "../spec_helper"

private def check_lean_tests_run(args : Array(String))
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(
    ["bash", "scripts/check_lean_tests.sh"] + args,
    output: output,
    error: error,
    chdir: File.expand_path("../..", __DIR__),
  )
  {status, output.to_s, error.to_s}
end

describe "check_lean_tests.sh" do
  it "passes its structure self-test" do
    status, output, _ = check_lean_tests_run(["--self-test"])
    status.success?.should be_true
    output.should contain("self-test passed")
  end

  it "rejects an unknown option" do
    status, _, error = check_lean_tests_run(["--bogus"])
    status.exit_code.should eq(2)
    error.should contain("unknown option --bogus")
  end
end
