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
    text.should contain("134 entries")
    text.should contain("0 problems")
  end

  it "keeps a declaration premise bound to its runtime observation" do
    ledger = JSON.parse(File.read(File.expand_path("../../scripts/premise_digests.json", __DIR__)))
    entry = ledger["entries"].as_a.find { |item| item["kind"] == "declaration" } || raise "declaration entry missing"
    observed = entry["evidence"]["observed"]
    observed["classes"].as_a.should_not be_empty
    observed["values"].as_a.should_not be_empty
  end

  it "rebuilds the declaration entry from the committed gem fixture" do
    dir = File.join(Dir.tempdir, "tartan-premise-ledger-#{Process.pid}-#{Random.rand(1_000_000)}")
    Dir.mkdir(dir)
    ledger = File.join(dir, "ledger.json")
    fixture = File.expand_path("../fixtures/declarations", __DIR__)
    code, text = premise_digests_run([
      "--save", "--ledger", ledger,
      "--declarations", File.join(fixture, "bigdecimal_external.json"),
      "--driver", "ruby #{File.join(fixture, "bigdecimal_driver.rb")}",
    ])
    code.should eq(0)
    text.should contain("134 premises")
    document = JSON.parse(File.read(ledger))
    entry = document["entries"].as_a.find { |item| item["kind"] == "declaration" } || raise "declaration missing"
    entry["evidence"]["observed"]["classes"].as_a.should contain("BigDecimal")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "rejects an unknown option" do
    code, text = premise_digests_run(["--nope"])
    code.should eq(2)
    text.should contain("unknown option --nope")
  end
end
