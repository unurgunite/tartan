require "../spec_helper"

private AGREES_SOURCE_SCRIPT = File.expand_path("../../scripts/check_agrees_source.rb", __DIR__)

private def agrees_source_run(arguments : Array(String), env : Hash(String, String) = {} of String => String) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [AGREES_SOURCE_SCRIPT, *arguments], env: env, output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

describe "scripts/check_agrees_source.rb" do
  it "reports a missing tartan binary with exit 2" do
    code, text = agrees_source_run([] of String, {"TARTAN_BIN" => "/nonexistent/tartan"})
    code.should eq(2)
    text.should contain("tartan binary not found")
  end

  it "checks the fixtures and catches a mutated program" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")
    pending!("bin/tartan is not built") unless File.exists?("bin/tartan")

    code, text = agrees_source_run(["--self-test"])
    code.should eq(0)
    text.should contain("mutated program caught")
  end
end
