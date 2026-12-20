require "../spec_helper"

describe "scripts/check_agrees.rb" do
  it "reports a missing tartan binary with exit 2" do
    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(
      "ruby", ["scripts/check_agrees.rb", "spec/fixtures/agrees"],
      env: {"TARTAN_BIN" => "/nonexistent/tartan"},
      output: output, error: error,
    )
    status.exit_code.should eq(2)
    error.to_s.should contain("tartan binary not found")
  end
end
