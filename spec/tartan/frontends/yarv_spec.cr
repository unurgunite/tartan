require "../../spec_helper"

private def yarv_fixture(name : String) : String
  File.expand_path("../../fixtures/yarv/#{name}", __DIR__)
end

private def yarv_declarations : Tartan::Contracts::Declarations::Set
  Tartan::Contracts::Declarations.load(yarv_fixture("declarations.json"))
end

private def yarv_ruby_available? : Bool
  !Process.find_executable("ruby").nil?
end

private def yarv_cli(arguments : Array(String)) : {Int32, String, String}
  output = IO::Memory.new
  error = IO::Memory.new
  code = Tartan::CLI.run(["yarv-audit", *arguments], output, error)
  {code, output.to_s, error.to_s}
end

describe Tartan::Frontends::YARV do
  it "parses a dump and produces IR methods that pass the validator" do
    document = Tartan::Frontends::YARV::Parser.parse(File.read(yarv_fixture("wrong_argc.json")), "wrong_argc.json")
    document.path.should eq("spec/fixtures/yarv/wrong_argc.rb")
    document.methods.size.should eq(1)
    instruction = document.methods.first.instructions[3]
    instruction.opcode.should eq("opt_plus")
    calldata = instruction.calldata || raise "missing calldata"
    calldata.mid.should eq("+")
    calldata.orig_argc.should eq(2)
    calldata.args_simple?.should be_true
  end

  it "normalizes absolute source paths under the working directory" do
    source = yarv_fixture("wrong_argc.json")
    text = File.read(source).gsub("spec/fixtures/yarv/wrong_argc.rb", File.expand_path("spec/fixtures/yarv/wrong_argc.rb"))
    document = Tartan::Frontends::YARV::Parser.parse(text, source)
    document.path.should eq("spec/fixtures/yarv/wrong_argc.rb")
    document.iseqs.each { |iseq| iseq.path.should eq("spec/fixtures/yarv/wrong_argc.rb") }
  end

  it "audits a saved dump without a ruby binary" do
    previous = ENV["RUBY"]?
    ENV["RUBY"] = "/nonexistent/ruby"
    code, output, error = yarv_cli(["--dump", yarv_fixture("wrong_argc.json"), "--declarations", yarv_fixture("declarations.json"), "--format", "json"])
    code.should eq(1)
    error.should be_empty
    payload = JSON.parse(output)
    payload["files"].as_a.map(&.as_s).should eq(["spec/fixtures/yarv/wrong_argc.rb"])
  ensure
    if previous
      ENV["RUBY"] = previous
    else
      ENV.delete("RUBY")
    end
  end

  it "rejects a malformed dump" do
    expect_raises(Tartan::Frontends::YARV::ParseError, /missing iseqs/) do
      Tartan::Frontends::YARV::Parser.parse("{}", "broken.json")
    end
    expect_raises(Tartan::Frontends::YARV::ParseError, /broken.json/) do
      Tartan::Frontends::YARV::Parser.parse("{", "broken.json")
    end
  end

  it "proves a correct call site and exits zero" do
    pending!("ruby is not on PATH") unless yarv_ruby_available?
    report = Tartan::Frontends::YARV.audit_file(yarv_fixture("correct.rb"), yarv_declarations)
    report.exit_code.should eq(0)
    report.proven.should eq(2)
    report.refuted.should eq(0)
    report.candidates?.should be_false
    report.methods.map(&.symbol).should eq(["Calc#add", "Calc#forward"])
    report.methods.each { |method| Tartan::IR::Validator.new(method).validate.should be_empty }
  end

  it "refutes an argument whose type contradicts the declaration with a witness" do
    pending!("ruby is not on PATH") unless yarv_ruby_available?
    report = Tartan::Frontends::YARV.audit_file(yarv_fixture("wrong.rb"), yarv_declarations)
    report.exit_code.should eq(1)
    report.refuted.should eq(1)
    site = report.sites.first
    site.callee.should eq("Integer#+")
    site.status.should eq("refuted")
    site.reason.to_s.should contain("witness")
  end

  it "refutes calldata argc that disagrees with the declared arity" do
    report = Tartan::Frontends::YARV.audit_dump(yarv_fixture("wrong_argc.json"), yarv_declarations)
    report.exit_code.should eq(1)
    report.refuted.should eq(1)
    report.sites.first.reason.to_s.should contain("calldata argc 2")
    report.sites.first.reason.to_s.should contain("witness")
  end

  it "flags an ARGS_SIMPLE assumption only when the user class overrides the operator" do
    pending!("ruby is not on PATH") unless yarv_ruby_available?
    report = Tartan::Frontends::YARV.audit_file(yarv_fixture("args_simple.rb"), yarv_declarations)
    report.exit_code.should eq(1)
    report.candidates.size.should eq(1)
    candidate = report.candidates.first
    candidate.kind.should eq("args_simple")
    candidate.message.should contain("ARGS_SIMPLE")
    candidate.message.should contain("Money")
    candidate.repro.should contain("--dump=insns")
  end

  it "records an undeclared operator assumption as a cutoff instead of staying silent" do
    pending!("ruby is not on PATH") unless yarv_ruby_available?
    report = Tartan::Frontends::YARV.audit_file(yarv_fixture("args_simple.rb"), yarv_declarations)
    report.candidates.map(&.message).none?(&.includes?("Counter")).should be_true
    assumption = report.cutoffs.find! { |event| event.reason == Tartan::IR::CutoffReason::MissingContract }
    assumption.symbol.should eq("Wallet#add")
    assumption.reason.to_token.should eq("cutoff.missing_contract")
    assumption.message.should contain("Wallet")
  end

  it "translates if/else branches into valid IR" do
    pending!("ruby is not on PATH") unless yarv_ruby_available?
    report = Tartan::Frontends::YARV.audit_file(yarv_fixture("branches.rb"), yarv_declarations)
    report.exit_code.should eq(0)
    report.methods.size.should eq(2)
    report.proven.should eq(4)
    report.methods.each { |method| Tartan::IR::Validator.new(method).validate.should be_empty }
  end

  it "translates while and until loops into IR::Loop and keeps unsupported control flow as cutoffs" do
    pending!("ruby is not on PATH") unless yarv_ruby_available?
    report = Tartan::Frontends::YARV.audit_file(yarv_fixture("limits.rb"), yarv_declarations)
    report.exit_code.should eq(0)
    report.methods.map(&.name).should eq(["loop_sum", "until_sum", "nested_loop"])
    report.methods.each { |method| Tartan::IR::Validator.new(method).validate.should be_empty }
    messages = report.cutoffs.map(&.message)
    messages.any?(&.includes?("break out of a loop")).should be_true
    messages.any?(&.includes?("rescue")).should be_true
    report.methods.map(&.name).should_not contain("break_loop")
  end

  it "emits IR::Loop for a while body and merges the local type" do
    pending!("ruby is not on PATH") unless yarv_ruby_available?
    report = Tartan::Frontends::YARV.audit_file(yarv_fixture("limits.rb"), yarv_declarations)
    method = report.methods.find!(&.name.==("loop_sum"))
    loop = method.body.as(Tartan::IR::Seq).exprs.find! { |expr| expr.is_a?(Tartan::IR::Loop) }
    loop.as(Tartan::IR::Loop).condition.should be_a(Tartan::IR::Call)
  end

  it "writes deterministic text and json reports through the CLI" do
    pending!("ruby is not on PATH") unless yarv_ruby_available?
    code, output, error = yarv_cli(["--declarations", yarv_fixture("declarations.json"), "--format", "json", yarv_fixture("correct.rb")])
    code.should eq(0)
    error.should be_empty
    payload = JSON.parse(output)
    payload["version"].should eq(1)
    payload["summary"]["proven"].should eq(2)
    payload["summary"]["refuted"].should eq(0)
    payload["methods"].as_a.each(&.["validated"].as_bool.should(be_true))

    text_code, text_output, text_error = yarv_cli(["--declarations", yarv_fixture("declarations.json"), yarv_fixture("wrong.rb")])
    text_code.should eq(1)
    text_error.should be_empty
    text_output.should contain("Calc#bad -> Integer#+: refuted")
    text_output.should contain("yarv-audit: 1 methods, 0 proven, 1 refuted")
  end

  it "exits two for setup and option errors" do
    code, _, error = yarv_cli(["--format", "xml", yarv_fixture("correct.rb")])
    code.should eq(2)
    error.should contain("unknown format xml")

    code, _, error = yarv_cli(["--bogus"])
    code.should eq(2)
    error.should contain("unknown option --bogus")

    code, _, error = yarv_cli(["/nonexistent/yarv-source.rb"])
    code.should eq(2)
    error.should contain("no such file")

    code, _, error = yarv_cli(["--declarations", "/nonexistent/yarv-declarations.json", yarv_fixture("correct.rb")])
    code.should eq(2)
    error.should contain("yarv-audit")
  end
end
