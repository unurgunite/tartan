require "../spec_helper"

private def helper_tools_available?
  return true if File.exists?(".cache/helper-tools/env.sh")
  %w[shellcheck actionlint rubocop].all? { |tool| Process.find_executable(tool) }
end

private def lint_helpers_run(args : Array(String))
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("./scripts/lint_helpers.sh", args, output: output, error: error)
  {status.exit_code, output.to_s, error.to_s}
end

describe "helper linters" do
  it "rejects an unknown option" do
    code, _, error = lint_helpers_run(["--nope"])
    code.should eq(2)
    error.should contain("unknown option --nope")
  end

  it "self-tests the shell, workflow and Ruby checks" do
    pending!("helper linters are not installed") unless helper_tools_available?
    code, output, error = lint_helpers_run(["--self-test"])
    code.should eq(0)
    output.should contain("self-test caught 3 bad files")
    error.should eq("")
  end

  it "accepts the repository scripts and workflows" do
    pending!("helper linters are not installed") unless helper_tools_available?
    code, output, error = lint_helpers_run([] of String)
    code.should eq(0)
    output.should contain("helper scripts, workflows and Ruby are clean")
    error.should eq("")
  end
end
