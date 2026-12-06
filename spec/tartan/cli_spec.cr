require "../spec_helper"

describe Tartan::CLI do
  it "prints the version" do
    output = IO::Memory.new
    code = Tartan::CLI.run(["--version"], output, output)

    code.should eq(0)
    output.to_s.should contain("tartan #{Tartan::VERSION}")
  end

  it "prints help" do
    output = IO::Memory.new
    code = Tartan::CLI.run(["--help"], output, output)

    code.should eq(0)
    output.to_s.should contain("Usage: tartan")
  end

  it "returns an error without a command" do
    error = IO::Memory.new
    code = Tartan::CLI.run(Array(String).new, STDOUT, error)

    code.should eq(2)
    error.to_s.should contain("Usage: tartan")
  end

  it "returns an error for an unknown command" do
    error = IO::Memory.new
    code = Tartan::CLI.run(["unknown"], STDOUT, error)

    code.should eq(2)
    error.to_s.should contain("Unknown command: unknown")
  end

  it "returns an error for a stub command" do
    error = IO::Memory.new
    code = Tartan::CLI.run(["verify"], STDOUT, error)

    code.should eq(2)
    error.to_s.should contain("not implemented")
  end

  it "reports the local toolchain" do
    output = IO::Memory.new
    code = Tartan::CLI.run(["doctor"], output, output)

    (code == 0 || code == 2).should be_true
    output.to_s.should contain("crystal")
    output.to_s.should contain("lean")
    output.to_s.should contain("lake")
    output.to_s.should contain("elan")
  end
end
