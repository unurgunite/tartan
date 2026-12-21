require "../spec_helper"

private def c_tooling_run(args : Array(String), env : Hash(String, String)? = nil)
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(
    "./scripts/c_tooling.sh",
    args,
    output: output,
    error: error,
    env: env,
  )
  {status.exit_code, output.to_s, error.to_s}
end

# An empty PATH and a missing clang-format make every tool look absent, which
# keeps the two failure examples independent of what the machine has installed.
private C_TOOLING_MISSING = {
  "PATH"                => "/usr/bin:/bin",
  "TARTAN_CLANG_FORMAT" => "/nonexistent/clang-format",
  "TARTAN_CLANG_TIDY"   => "/nonexistent/clang-tidy",
  "TARTAN_CPPCHECK"     => "/nonexistent/cppcheck",
  "TARTAN_CLANG"        => "/nonexistent/clang",
}

describe "scripts/c_tooling.sh" do
  it "skips a missing tool without --strict" do
    args = [] of String
    code, output, _ = c_tooling_run(args, C_TOOLING_MISSING)
    code.should eq(0)
    output.should contain("skipping clang-format")
  end

  it "fails on a missing tool under --strict" do
    code, _, error = c_tooling_run(["--strict"], C_TOOLING_MISSING)
    code.should eq(2)
    error.should contain("is not installed")
  end

  it "rejects an unknown option" do
    code, _, error = c_tooling_run(["--nope"])
    code.should eq(2)
    error.should contain("unknown option --nope")
  end
end
