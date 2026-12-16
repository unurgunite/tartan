require "../spec_helper"

describe "scripts/measure.sh" do
  it "reports a missing Lean toolchain with exit 2" do
    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(
      "bash", ["scripts/measure.sh"],
      env: {"PATH" => "/usr/bin:/bin"}, output: output, error: error,
    )
    status.exit_code.should eq(2)
    error.to_s.should contain("Lean is not available")
  end
end
