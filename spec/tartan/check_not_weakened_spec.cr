require "../spec_helper"

private def not_weakened_run(args : Array(String))
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", ["scripts/check_not_weakened.rb"] + args, output: output, error: error)
  {status.exit_code, output.to_s, error.to_s}
end

describe "scripts/check_not_weakened.rb" do
  it "passes its clean and refusal self-tests" do
    code, output, _ = not_weakened_run(["--self-test"])
    code.should eq(0)
    output.should contain("clean and refusal cases passed")
  end

  it "requires both revisions" do
    code, _, error = not_weakened_run([] of String)
    code.should eq(2)
    error.should contain("--base and --head are required")
  end

  it "rejects an unknown option" do
    code, _, error = not_weakened_run(["--nope"])
    code.should eq(2)
    error.should contain("unknown option --nope")
  end
end
