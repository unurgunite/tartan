require "../spec_helper"

private YARV_DUMP_SCRIPT = File.expand_path("../../scripts/yarv_dump.rb", __DIR__)
private YARV_DUMP_SOURCE = File.expand_path("../../corpus/ruby/proven_refl.rb", __DIR__)

private def yarv_dump_run(arguments : Array(String)) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [YARV_DUMP_SCRIPT, *arguments], output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

describe "scripts/yarv_dump.rb" do
  it "self-tests the flattened tree and the cross-check" do
    code, text = yarv_dump_run(["--self-test"])
    code.should eq(0)
    text.should contain("yarv_dump self-test: flattened tree, cross-check and mismatch caught")
  end

  it "dumps a real file with calldata and leaves" do
    code, text = yarv_dump_run([YARV_DUMP_SOURCE])
    code.should eq(0)
    payload = JSON.parse(text)
    payload["schema_version"].should eq(1)
    payload["path"].as_s.should eq("corpus/ruby/proven_refl.rb")
    payload["iseqs"].as_a.each(&.["path"].as_s.should_not(start_with("/")))
    method = payload["iseqs"].as_a.find! { |iseq| iseq["type"] == "method" }
    method["name"].should eq("refl")
    instructions = method["instructions"].as_a
    instructions.map { |instruction| instruction["opcode"] }.should eq(
      ["putobject_INT2FIX_1_", "putobject", "opt_plus", "leave"],
    )
    plus = instructions.find! { |instruction| instruction["opcode"] == "opt_plus" }
    plus["calldata"]["mid"].should eq("+")
    plus["calldata"]["orig_argc"].should eq(1)
  end

  it "cross-checks the dump against the text disassembly" do
    code, text = yarv_dump_run(["--cross-check", YARV_DUMP_SOURCE])
    code.should eq(0)
    JSON.parse(text)["iseqs"].as_a.size.should be >= 1
  end

  it "rejects unknown options and missing paths" do
    code, text = yarv_dump_run(["--bogus"])
    code.should eq(2)
    text.should contain("unknown option --bogus")

    code, text = yarv_dump_run(["/nonexistent/yarv-dump.rb"])
    code.should eq(2)
    text.should contain("no such file")
  end
end
