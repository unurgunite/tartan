require "../spec_helper"

private def self_coverage_run(args : Array(String), env : Hash(String, String)? = nil)
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(
    ["ruby", "scripts/check_self_coverage.rb"] + args,
    output: output,
    error: error,
    env: env,
  )
  {status.exit_code, output.to_s, error.to_s}
end

describe "scripts/check_self_coverage.rb" do
  it "refuses to run without a built binary" do
    code, _, error = self_coverage_run([] of String, {"TARTAN_BIN" => "/nonexistent/tartan"})
    code.should eq(2)
    error.should contain("no tartan binary at /nonexistent/tartan")
  end

  it "rejects an unknown option" do
    code, _, error = self_coverage_run(["--nope"])
    code.should eq(2)
    error.should contain("unknown option --nope")
  end
end
