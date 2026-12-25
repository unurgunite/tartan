require "../spec_helper"

private CHECK_CONTRACTS_SCRIPT = File.expand_path("../../scripts/check_contracts.rb", __DIR__)

private def check_contracts_run(arguments : Array(String)) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [CHECK_CONTRACTS_SCRIPT, *arguments], output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

describe "scripts/check_contracts.rb" do
  it "catches a wrong return type in both languages" do
    pending!("crystal is not on PATH") unless Process.find_executable("crystal")

    code, text = check_contracts_run(["--self-test"])
    code.should eq(0)
    text.should contain("ruby self-test caught the wrong return type")
    text.should contain("crystal self-test caught the wrong return type")
  end

  it "matches the bundled Ruby contracts" do
    code, text = check_contracts_run(["--language", "ruby"])
    code.should eq(0)
    text.should contain("entries=67")
    text.should contain("mismatches=0")
    text.should contain("mutations=0")
    text.should contain("nondeterministic=0")
  end

  it "reports observed runtime classes and values as json" do
    code, text = check_contracts_run(["--language", "ruby", "--json"])
    code.should eq(0)
    document = JSON.parse(text)
    document["summary"]["entries"].as_i.should eq(67)
    entry = document["entries"].as_a.find { |item| item["key"] == "Array#any?/0" } || raise "Array#any?/0 missing"
    entry["observed"]["classes"].as_a.map(&.as_s).should contain("TrueClass")
    entry["observed"]["values"].as_a.should_not be_empty
  end

  it "rejects an unknown language" do
    code, text = check_contracts_run(["--language", "elixir"])
    code.should eq(2)
    text.should contain("unknown language elixir")
  end
end
