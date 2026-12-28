require "../spec_helper"
require "json"

private YARV_INSNS_SCRIPT   = File.expand_path("../../scripts/yarv_insns.rb", __DIR__)
private YARV_INSNS_BASELINE = File.expand_path("../../scripts/yarv_insns.json", __DIR__)
private YARV_INSNS_CORPUS   = File.join(
  ENV.fetch("TARTAN_CRUBY_CACHE", File.join(ENV["HOME"]? || Dir.tempdir, ".cache", "tartan", "cruby")),
  "ruby-4.0.3"
)

private def yarv_insns_run(arguments : Array(String)) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [YARV_INSNS_SCRIPT, *arguments], output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

private def yarv_corpus_available? : Bool
  File.file?(File.join(YARV_INSNS_CORPUS, "insns.def"))
end

private def with_yarv_dump(content : String, &)
  path = File.join(Dir.tempdir, "tartan-yarv-dump-#{Process.pid}-#{Random.rand(1_000_000)}.txt")
  File.write(path, content)
  begin
    yield path
  ensure
    File.delete(path) if File.exists?(path)
  end
end

describe "scripts/yarv_insns.rb" do
  it "recorded baseline has no duplicate instruction names" do
    rows = JSON.parse(File.read(YARV_INSNS_BASELINE))["instructions"].as_a
    names = rows.map(&.["name"].as_s)
    names.uniq.size.should eq(names.size)
    names.size.should eq(112)
    %w[getlocal_WC_0 setlocal_WC_1 putobject_INT2FIX_1_].each { |name| names.should contain(name) }
  end

  it "self-test catches a substituted push and an extra pop" do
    pending!("CRuby corpus is not cached") unless yarv_corpus_available?
    code, text = yarv_insns_run(["--self-test"])
    code.should eq(0)
    text.should contain("substituted push, extra pop and stack edge cases caught")
  end

  it "checks the table against the committed baseline" do
    pending!("CRuby corpus is not cached") unless yarv_corpus_available?
    code, text = yarv_insns_run(["--check"])
    code.should eq(0)
    text.should contain("112 instructions match")
  end

  it "catches a substituted push in the baseline" do
    pending!("CRuby corpus is not cached") unless yarv_corpus_available?
    document = JSON.parse(File.read(YARV_INSNS_BASELINE))
    row = document["instructions"].as_a.find! { |entry| entry["name"] == "opt_plus" }
    row.as_h["pushes"] = JSON::Any.new("VALUE val, VALUE val2")
    with_yarv_dump(document.to_json) do |path|
      code, text = yarv_insns_run(["--check", "--baseline", path])
      code.should eq(1)
      text.should contain("opt_plus changed")
    end
  end

  it "reports an unknown opcode with its count instead of dropping it" do
    pending!("CRuby corpus is not cached") unless yarv_corpus_available?
    dump = <<-DUMP
      == disasm: #<ISeq:t@t.rb:1 (1,0)-(1,5)>
      0000 putobject 1 (   1)[Li]
      0002 bogus_opcode 7 (   2)[Li]
      0004 leave (   3)[Re]
      DUMP
    with_yarv_dump(dump) do |path|
      code, text = yarv_insns_run(["--dump", path, "--json"])
      code.should eq(0)
      report = JSON.parse(text)
      report["unknown"]["bogus_opcode"].should eq(1)
      report["candidates"].as_a.should be_empty
    end
  end

  it "reports an extra pop as a candidate with the source line" do
    pending!("CRuby corpus is not cached") unless yarv_corpus_available?
    dump = <<-DUMP
      == disasm: #<ISeq:t@t.rb:1 (1,0)-(1,5)>
      0000 putobject 1 (   1)[Li]
      0002 pop (   2)[Li]
      0003 pop (   3)[Li]
      0004 leave (   4)[Re]
      DUMP
    with_yarv_dump(dump) do |path|
      code, text = yarv_insns_run(["--dump", path])
      code.should eq(1)
      text.should contain("#{path}:3: t: pop at 0003")
    end
  end

  it "subtracts a keyword block argument whose flag follows kw:[#<Symbol:...>]" do
    pending!("CRuby corpus is not cached") unless yarv_corpus_available?
    dump = <<-DUMP
      == disasm: #<ISeq:t@t.rb:1 (1,0)-(1,5)>
      0000 putself
      0001 putobject 1
      0003 getblockparamproxy b@0, 0
      0006 send <calldata!mid:g, argc:1, kw:[#<Symbol:0x1>], ARGS_BLOCKARG|KWARG>, nil
      0009 leave
      DUMP
    with_yarv_dump(dump) do |path|
      code, text = yarv_insns_run(["--dump", path, "--json"])
      code.should eq(0)
      JSON.parse(text)["candidates"].as_a.should be_empty
    end
  end

  it "stops a linear walk at the first leave instead of the dead code after it" do
    pending!("CRuby corpus is not cached") unless yarv_corpus_available?
    dump = <<-DUMP
      == disasm: #<ISeq:t@t.rb:1 (1,0)-(1,5)>
      0000 putobject 1
      0002 leave
      0003 putnil
      0004 leave
      DUMP
    with_yarv_dump(dump) do |path|
      code, text = yarv_insns_run(["--dump", path, "--json"])
      code.should eq(0)
      JSON.parse(text)["candidates"].as_a.should be_empty
    end
  end

  it "uses sp_inc for an instruction whose pops use the ... prefix" do
    pending!("CRuby corpus is not cached") unless yarv_corpus_available?
    dump = <<-DUMP
      == disasm: #<ISeq:t@t.rb:1 (1,0)-(1,5)>
      0000 putobject 1
      0002 dup
      0003 opt_case_dispatch <cdhash>, 7
      0006 leave
      DUMP
    with_yarv_dump(dump) do |path|
      code, text = yarv_insns_run(["--dump", path, "--json"])
      code.should eq(0)
      JSON.parse(text)["candidates"].as_a.should be_empty
    end
  end

  it "passes the stack check over the Ruby corpus and samples" do
    pending!("CRuby corpus is not cached") unless yarv_corpus_available?
    code, text = yarv_insns_run([] of String)
    code.should eq(0)
    text.should contain("4 files checked, 0 candidates, 0 unknown opcodes")
    text.should contain("No stack candidates.")
  end
end
