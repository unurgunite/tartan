require "../spec_helper"

private def run_premise_digests_cli(args : Array(String)) : Tuple(Int32, String, String)
  output = IO::Memory.new
  error = IO::Memory.new
  code = Tartan::CLI.run(["premise-digests"] + args, output, error)
  {code, output.to_s, error.to_s}
end

private def with_digest_source(source : String, &)
  dir = File.join(Dir.tempdir, "tartan-premise-digests-#{Process.pid}-#{Random.rand(1_000_000)}")
  path = File.join(dir, "sample.rb")
  Dir.mkdir(dir)
  File.write(path, source)
  yield path
ensure
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

describe "tartan premise-digests" do
  it "prints active definitions as json" do
    with_digest_source("class Calc\n  def echo(x)\n    x\n  end\nend\n") do |path|
      code, output, error = run_premise_digests_cli([path, "--format", "json"])
      code.should eq(0)
      error.should be_empty
      payload = JSON.parse(output)
      payload["version"].as_i.should eq(1)
      definition = payload["definitions"].as_a.first
      definition["symbol"].as_s.should eq("Calc#echo")
      definition["line"].as_i.should eq(2)
      definition["digest"].as_s.size.should eq(64)
    end
  end

  it "refuses unknown formats and missing paths" do
    code, _output, error = run_premise_digests_cli(["--format", "yaml", "x.rb"])
    code.should eq(2)
    error.should contain("unknown format yaml")

    code, _output, error = run_premise_digests_cli([] of String)
    code.should eq(2)
    error.should contain("missing input path")
  end
end
