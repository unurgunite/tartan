require "../spec_helper"

private def lean_payload : String
  method = Tartan::IR::Method.new(
    "emitted",
    [] of Tartan::IR::Parameter,
    Tartan::IR::Type::IntTy.new,
    Tartan::IR::Literal.new(1),
  )
  Tartan::IR::Serializer.dump_method(method)
end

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
    code = Tartan::CLI.run(["server"], STDOUT, error)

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

  it "reports the stub command as unimplemented" do
    error = IO::Memory.new
    code = Tartan::CLI.run(["server"], STDOUT, error)

    code.should eq(2)
    error.to_s.should contain("tartan server is not implemented")
  end

  it "prints cache help" do
    output = IO::Memory.new
    code = Tartan::CLI.run(["cache", "--help"], output, output)

    code.should eq(0)
    output.to_s.should contain("Usage: tartan cache")
  end

  it "emits a Lean module from method JSON" do
    File.tempfile("tartan-method", ".json") do |file|
      file.print lean_payload
      file.flush
      output = IO::Memory.new
      error = IO::Memory.new
      code = Tartan::CLI.run(["lean", file.path], output, error)

      code.should eq(0)
      output.to_s.should contain("def emitted")
      output.to_s.should contain("theorem emitted_sound")
      error.to_s.should be_empty
    end
  end

  it "writes the Lean module to an output path" do
    File.tempfile("tartan-out", ".lean") do |output_file|
      File.tempfile("tartan-method", ".json") do |input_file|
        input_file.print lean_payload
        input_file.flush
        error = IO::Memory.new
        code = Tartan::CLI.run(["lean", input_file.path, "--output", output_file.path], IO::Memory.new, error)

        code.should eq(0)
        File.read(output_file.path).should contain("def emitted")
        error.to_s.should be_empty
      end
    end
  end

  it "prints lean command help" do
    output = IO::Memory.new
    code = Tartan::CLI.run(["lean", "--help"], output, output)

    code.should eq(0)
    output.to_s.should contain("Usage: tartan lean")
  end

  it "reports invalid method JSON" do
    File.tempfile("tartan-method", ".json") do |file|
      file.print "{"
      file.flush
      error = IO::Memory.new
      code = Tartan::CLI.run(["lean", file.path], IO::Memory.new, error)

      code.should eq(2)
      error.to_s.should contain("tartan lean:")
    end
  end

  it "requires lake for lean --check" do
    original_path = ENV["PATH"]?
    begin
      ENV["PATH"] = ""
      File.tempfile("tartan-method", ".json") do |file|
        file.print lean_payload
        file.flush
        error = IO::Memory.new
        code = Tartan::CLI.run(["lean", file.path, "--check"], IO::Memory.new, error)

        code.should eq(2)
        error.to_s.should contain("lake not found on PATH")
      end
    ensure
      if original_path
        ENV["PATH"] = original_path
      else
        ENV.delete("PATH")
      end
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
