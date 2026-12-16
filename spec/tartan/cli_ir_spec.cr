require "../spec_helper"

private def with_ir_source(source : String, extension : String = "cr", &)
  dir = File.join(Dir.tempdir, "tartan-ir-#{Process.pid}-#{Random.rand(1_000_000)}")
  path = File.join(dir, "sample.#{extension}")
  Dir.mkdir(dir)
  File.write(path, source)
  yield path
ensure
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

private def run_ir_cli(
  args : Array(String),
  input : IO = IO::Memory.new,
) : Tuple(Int32, String, String)
  output_io = IO::Memory.new
  error_io = IO::Memory.new
  code = Tartan::CLI.run(["ir"] + args, output_io, error_io, input)
  {code, output_io.to_s, error_io.to_s}
end

describe "tartan ir" do
  it "prints a JSON array of canonical methods" do
    with_ir_source("def bump(value : Int32) : Int32\n  value + 1\nend") do |path|
      code, output, error = run_ir_cli([path])

      code.should eq(0)
      error.should be_empty
      output.should start_with(%([{"name":"bump"))
      output.should contain(%("params":[{"name":"value","type":{"kind":"int"}}]))
    end
  end

  it "writes the payload to the given path" do
    with_ir_source("def bump(value : Int32) : Int32\n  value + 1\nend") do |path|
      target = "#{path}.json"
      code, output, _error = run_ir_cli([path, "--output", target])

      code.should eq(0)
      output.should be_empty
      File.read(target).should contain(%("name":"bump"))
      File.delete(target)
    end
  end

  it "reports a missing input path" do
    code, _output, error = run_ir_cli([] of String)

    code.should eq(2)
    error.should contain("missing input path")
  end

  it "rejects an unknown option" do
    code, _output, error = run_ir_cli(["--bogus"])

    code.should eq(2)
    error.should contain("unknown option --bogus")
  end

  it "reports a parse error" do
    with_ir_source("def broken(") do |path|
      code, _output, error = run_ir_cli([path])

      code.should eq(2)
      error.should contain("tartan ir:")
    end
  end

  it "reports cutoffs and exits with an error" do
    source = "def ok : Int32\n  1 + 2\nend\ndef odd(x) : String\n  x\nend"
    with_ir_source(source) do |path|
      code, output, error = run_ir_cli([path])

      code.should eq(2)
      error.should contain("cutoff.missing_contract")
      error.should contain("hint:")
      output.should contain(%("name":"ok"))
    end
  end

  it "keeps the file when one method hits a translator bug" do
    source = "def broken\n  old = wrap(1) do |arg|\n    old.call(arg)\n  end\n  old\nend\n\ndef fine\n  1 + 2\nend\n"
    with_ir_source(source, "rb") do |path|
      code, output, error = run_ir_cli([path, "--format", "json"])

      code.should eq(2)
      error.should contain("internal error: unknown local variable: old")
      output.should contain(%([{"name":"fine"))
      output.should_not contain("broken")
    end
  end

  it "prints valid json for every corpus and sample file" do
    Dir.glob("corpus/{crystal,ruby}/*.{cr,rb}").concat(Dir.glob("samples/crystal/*.cr")).each do |path|
      code, output, _error = run_ir_cli([path, "--format", "json"])

      {0, 2}.should contain(code)
      JSON.parse(output).should be_a(JSON::Any)
    end
  end

  it "prints a text summary" do
    with_ir_source("def bump(value : Int32) : Int32\n  value + 1\nend") do |path|
      code, output, error = run_ir_cli([path, "--format", "text"])

      code.should eq(0)
      error.should be_empty
      output.should eq("bump: Tartan.Ty.intTy\n")
    end
  end

  it "writes cutoffs as a SARIF log" do
    source = "def ok : Int32\n  1 + 2\nend\ndef odd(x) : String\n  x\nend"
    with_ir_source(source) do |path|
      code, output, error = run_ir_cli([path, "--format", "sarif"])

      code.should eq(2)
      error.should be_empty
      document = JSON.parse(output)
      document["version"].as_s.should eq("2.1.0")
      run = document["runs"].as_a.first
      result = run["results"].as_a.first
      result["ruleId"].as_s.should eq("cutoff.missing_contract")
      result["properties"]["hint"].as_s.should_not be_empty
      run["properties"]["exit_code"].as_s.should eq("2")
    end
  end

  it "rejects an unknown format" do
    with_ir_source("def ok : Int32\n  1 + 2\nend") do |path|
      code, _output, error = run_ir_cli([path, "--format", "yaml"])

      code.should eq(2)
      error.should contain("unknown format yaml")
    end
  end

  it "prints usage for --help" do
    code, output, _error = run_ir_cli(["--help"])

    code.should eq(0)
    output.should contain("Usage: tartan ir")
  end
end

private def with_ir_ruby_source(source : String, &)
  dir = File.join(Dir.tempdir, "tartan-ir-rb-#{Process.pid}-#{Random.rand(1_000_000)}")
  path = File.join(dir, "sample.rb")
  Dir.mkdir(dir)
  File.write(path, source)
  yield path
ensure
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

describe "tartan ir on Ruby" do
  it "translates a Ruby file through the Ruby frontend" do
    with_ir_ruby_source("class Counter\n  def label\n    1 + 2\n  end\nend") do |path|
      code, output, error = run_ir_cli([path])

      code.should eq(0)
      error.should be_empty
      output.should contain(%("owner":"Counter"))
      output.should contain(%("return_type":{"kind":"int"}))
    end
  end
end

private def with_declarations(entries : String, &)
  dir = File.join(Dir.tempdir, "tartan-decl-#{Process.pid}-#{Random.rand(1_000_000)}")
  path = File.join(dir, "signatures.json")
  Dir.mkdir(dir)
  File.write(path, %({"schema_version":1,"source":"rbs","source_version":"rbs 4.1.3","methods":[#{entries}]}))
  yield path
ensure
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

describe "tartan ir --declarations" do
  source = "class Calc\n  def bump(value)\n    value + 1\n  end\nend"
  entries = <<-JSON
    {"owner":"Calc","method":"bump","class_method":false,
     "params":[{"name":"value","type":"Int","kind":"required"}],"return_type":"String"}
    JSON

  it "binds the declared parameter and return types" do
    with_ir_ruby_source(source) do |path|
      with_declarations(entries) do |declarations|
        code, output, error = run_ir_cli([path, "--declarations", declarations])

        code.should eq(0)
        error.should contain("declaration for Calc#bump promises")
        output.should contain(%("params":[{"name":"value","type":{"kind":"int"}}]))
        output.should contain(%("return_type":{"kind":"string"}))
      end
    end
  end

  it "reads the declarations document from stdin" do
    with_ir_ruby_source(source) do |path|
      document = %({"schema_version":1,"source":"rbs","source_version":"rbs 4.1.3","methods":[#{entries}]})
      code, output, error = run_ir_cli([path, "--declarations", "-"], IO::Memory.new(document))

      code.should eq(0)
      error.should contain("declaration for Calc#bump promises")
      output.should contain(%("params":[{"name":"value","type":{"kind":"int"}}]))
      output.should contain(%("return_type":{"kind":"string"}))
    end
  end

  it "stops on a declarations file that does not load" do
    with_ir_ruby_source(source) do |path|
      code, _output, error = run_ir_cli([path, "--declarations", "/nonexistent/signatures.json"])

      code.should eq(2)
      error.should contain("cannot read declarations")
    end
  end

  it "requires a value" do
    code, _output, error = run_ir_cli(["sample.rb", "--declarations"])
    code.should eq(2)
    error.should contain("--declarations requires a value")
  end
end
