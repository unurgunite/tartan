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

  it "prints server help" do
    output = IO::Memory.new
    code = Tartan::CLI.run(["server", "--help"], output, output)

    code.should eq(0)
    output.to_s.should contain("Usage: tartan server")
    output.to_s.should contain("--workspace")
  end

  it "rejects a bad server option" do
    error = IO::Memory.new
    code = Tartan::CLI.run(["server", "--sockett"], STDOUT, error)

    code.should eq(2)
    error.to_s.should contain("unknown option --sockett")
  end

  it "requires a value for the server workspace" do
    error = IO::Memory.new
    code = Tartan::CLI.run(["server", "--workspace"], STDOUT, error)

    code.should eq(2)
    error.to_s.should contain("--workspace requires a value")
  end

  it "rejects a server workspace that is not a directory" do
    File.tempfile("tartan-workspace") do |file|
      error = IO::Memory.new
      code = Tartan::CLI.run(["server", "--workspace", file.path], STDOUT, error)

      code.should eq(2)
      error.to_s.should contain("is not a directory")
    end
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

  it "reports the toolchain as json" do
    output = IO::Memory.new
    error = IO::Memory.new
    code = Tartan::CLI.run(["doctor", "--format", "json"], output, error)

    (code == 0 || code == 2).should be_true
    error.to_s.should be_empty
    payload = JSON.parse(output.to_s)
    payload["version"].as_i.should eq(1)
    payload["tools"].as_a.map(&.["name"].as_s).should eq(["lean", "lake", "elan", "cc", "clang", "prism"])
    payload["tools"].as_a.map(&.["required"].as_bool).should eq([true, true, true, true, false, true])
    payload["ok"].as_bool.should eq(code == 0)
  end

  it "treats build tools as optional outside a source checkout" do
    dir = File.join(Dir.tempdir, "tartan-doctor-#{Process.pid}")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "lean-toolchain"), "leanprover/lean4:v4.36.0\n")
    begin
      Dir.cd(dir) do
        output = IO::Memory.new
        code = Tartan::CLI.run(["doctor", "--format", "json"], output, IO::Memory.new)
        payload = JSON.parse(output.to_s)

        payload["tools"].as_a.map(&.["required"].as_bool).should eq([true, true, true, false, false, false])
        payload["ok"].as_bool.should eq(code == 0)
      end
    ensure
      File.delete(File.join(dir, "lean-toolchain"))
      Dir.delete(dir)
    end
  end

  it "prints doctor help and refuses an unknown format" do
    output = IO::Memory.new
    code = Tartan::CLI.run(["doctor", "--help"], output, IO::Memory.new)
    code.should eq(0)
    output.to_s.should contain("Usage: tartan doctor")

    error = IO::Memory.new
    Tartan::CLI.run(["doctor", "--format", "yaml"], IO::Memory.new, error).should eq(2)
    error.to_s.should contain("unknown format yaml")
  end

  it "prints help for every command" do
    %w[verify ir coverage corpus cert premises premise-digests lean server cache c-audit zjit-audit yjit-audit yarv-audit doctor].each do |command|
      output = IO::Memory.new
      error = IO::Memory.new
      code = Tartan::CLI.run([command, "--help"], output, error)

      code.should eq(0)
      output.to_s.should contain("Usage: tartan #{command}")
      error.to_s.should be_empty
    end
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

  it "wraps the Lean module as json" do
    File.tempfile("tartan-method", ".json") do |file|
      file.print lean_payload
      file.flush
      output = IO::Memory.new
      error = IO::Memory.new
      code = Tartan::CLI.run(["lean", file.path, "--format", "json"], output, error)

      code.should eq(0)
      error.to_s.should be_empty
      payload = JSON.parse(output.to_s)
      payload["version"].as_i.should eq(1)
      payload["symbol"].as_s.should eq("emitted")
      payload["module"].as_s.should contain("def emitted")
    end
  end

  it "rejects an unknown lean format" do
    File.tempfile("tartan-method", ".json") do |file|
      file.print lean_payload
      file.flush
      error = IO::Memory.new
      code = Tartan::CLI.run(["lean", file.path, "--format", "yaml"], IO::Memory.new, error)

      code.should eq(2)
      error.to_s.should contain("unknown format yaml")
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
