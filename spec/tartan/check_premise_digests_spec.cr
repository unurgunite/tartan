require "../spec_helper"

private PREMISE_DIGESTS_SCRIPT = File.expand_path("../../scripts/check_premise_digests.rb", __DIR__)

private def premise_digests_run(arguments : Array(String)) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [PREMISE_DIGESTS_SCRIPT, *arguments], output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

describe "scripts/check_premise_digests.rb" do
  it "passes its self-test" do
    code, text = premise_digests_run(["--self-test"])
    code.should eq(0)
    text.should contain("premise-digests: self-test passed")
  end

  it "checks the committed ledger" do
    code, text = premise_digests_run(["--check"])
    code.should eq(0)
    text.should contain("133 entries")
    text.should contain("0 problems")
  end

  it "rejects an unknown option" do
    code, text = premise_digests_run(["--nope"])
    code.should eq(2)
    text.should contain("unknown option --nope")
  end
end
