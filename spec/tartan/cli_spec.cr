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

  it "accepts the short version and help flags" do
    ["--version", "-v"].each do |flag|
      output = IO::Memory.new
      Tartan::CLI.run([flag], output, output).should eq(0)
      output.to_s.should contain("tartan #{Tartan::VERSION}")
    end

    ["--help", "-h", "help"].each do |flag|
      output = IO::Memory.new
      Tartan::CLI.run([flag], output, output).should eq(0)
      output.to_s.should contain("Usage: tartan")
    end
  end

  it "reports every stub command as unimplemented" do
    ["verify", "ir", "lean", "server", "cache"].each do |command|
      error = IO::Memory.new
      code = Tartan::CLI.run([command], STDOUT, error)

      code.should eq(2)
      error.to_s.should contain("tartan #{command} is not implemented")
    end
  end

  it "reports a missing Lean toolchain" do
    original_path = ENV["PATH"]?
    begin
      ENV["PATH"] = ""
      output = IO::Memory.new
      code = Tartan::CLI.run(["doctor"], output, output)

      code.should eq(2)
      output.to_s.should contain("lean    missing")
      output.to_s.should contain("Toolchain incomplete.")
    ensure
      if original_path
        ENV["PATH"] = original_path
      else
        ENV.delete("PATH")
      end
    end
  end
end
