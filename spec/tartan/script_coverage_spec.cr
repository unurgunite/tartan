require "../spec_helper"

private def script_coverage_run(args : Array(String))
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(
    ["ruby", "scripts/check_script_coverage.rb"] + args,
    output: output,
    error: error,
  )
  {status.exit_code, output.to_s, error.to_s}
end

describe "scripts/check_script_coverage.rb" do
  it "rejects an unknown option" do
    code, _, error = script_coverage_run(["--nope"])
    code.should eq(2)
    error.should contain("unknown option --nope")
  end

  it "self-tests the line and branch ratchets" do
    code, output, error = script_coverage_run(["--self-test"])
    code.should eq(0)
    output.should contain("line and branch ratchets, baseline rows and exclusions passed")
    error.should eq("")
  end
end
