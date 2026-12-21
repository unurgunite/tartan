require "../spec_helper"

describe "scripts/check_round_trip.rb" do
  it "reports a missing tartan binary with exit 2" do
    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(
      "ruby", ["scripts/check_round_trip.rb", "spec/fixtures/agrees"],
      env: {"TARTAN_BIN" => "/nonexistent/tartan"},
      output: output, error: error,
    )
    status.exit_code.should eq(2)
    error.to_s.should contain("tartan binary not found")
  end

  it "round-trips the pure fixtures without a divergence" do
    next pending! unless File.exists?("bin/tartan")

    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(
      "ruby", ["scripts/check_round_trip.rb", "spec/fixtures/agrees"],
      env: {"TARTAN_BIN" => File.expand_path("bin/tartan")},
      output: output, error: error,
    )
    status.exit_code.should eq(0)
    output.to_s.should contain("divergences=0")
  end

  it "catches a program that evaluates a side effect twice" do
    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(
      "ruby", ["scripts/check_round_trip.rb", "--self-test"],
      output: output, error: error,
    )
    status.exit_code.should eq(0)
    output.to_s.should contain("double evaluation caught")
  end
end
