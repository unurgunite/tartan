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

  it "needs a Ruby with parseable headers for --self-test under --strict" do
    env = C_TOOLING_MISSING.merge({"HOME" => "/nonexistent", "PATH" => "/usr/bin:/bin"})
    code, _, error = c_tooling_run(["--strict", "--self-test"], env)
    code.should eq(2)
    error.should contain("self-test needs a Ruby")
  end
end

describe "scripts/c_sanitizers.sh" do
  it "catches the unguarded read that the audit reports" do
    unless Process.find_executable("clang")
      pending!("clang is not on PATH")
    end
    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run("./scripts/c_sanitizers.sh", output: output, error: error)
    status.exit_code.should eq(0)
    output.to_s.should contain("guarded run clean, unguarded read caught")
  end

  it "reports a missing compiler" do
    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(
      "./scripts/c_sanitizers.sh",
      output: output,
      error: error,
      env: {"TARTAN_CLANG" => "/nonexistent/clang", "PATH" => "/usr/bin:/bin"},
    )
    status.exit_code.should eq(2)
    error.to_s.should contain("is not installed")
  end
end
