require "../spec_helper"

describe "scripts/bootstrap_lean.sh" do
  it "checks the pinned toolchain without downloading it" do
    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(
      "bash", ["scripts/bootstrap_lean.sh", "--check"],
      env: {"PATH" => "/usr/bin:/bin"}, output: output, error: error,
    )
    status.exit_code.should eq(2)
    error.to_s.should contain("is not available")
    error.to_s.should contain("scripts/bootstrap_lean.sh")
  end

  it "refuses an unknown option" do
    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(
      "bash", ["scripts/bootstrap_lean.sh", "--bogus"],
      output: output, error: error,
    )
    status.exit_code.should eq(2)
    error.to_s.should contain("unknown option --bogus")
  end
end
