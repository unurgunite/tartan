require "../../spec_helper"

private def zjit_sample_dump : String
  <<-HIR
    Optimized HIR:
    fn add@sample.rb:1:
    bb0():
      EntryPoint interpreter
      v1:BasicObject = GetLocal :a, l0, SP@5
      v2:BasicObject = GetLocal :b, l0, SP@4
      v3:Fixnum = GuardType v1, Fixnum
      v4:Fixnum = GuardType v2, Fixnum
      v5:Fixnum = FixnumAdd v3, v4
      Return v5

    Optimized HIR:
    fn clamp@sample.rb:5:
    bb0():
      EntryPoint interpreter
      v1:BasicObject = GetLocal :x, l0, SP@4
      v2:Fixnum[0] = Const Value(0)
      v3:Fixnum = GuardType v1, Fixnum
      v4:BoolExact = FixnumGt v3, v2
      v5:CBool = Test v4
      IfFalse v5, bb1()
      Return v3
    bb1():
      Return v2

    HIR
end

private def zjit_string_dump : String
  <<-HIR
    Optimized HIR:
    fn build@sample.rb:2:
    bb0():
      EntryPoint interpreter
      v1:BasicObject = GetLocal :a, l0, SP@5
      v2:BasicObject = GetLocal :b, l0, SP@4
      v3:String = GuardType v1, String
      v4:StringExact[VALUE(0x100cb41d8)] = Const Value(VALUE(0x100cb41d8))
      v5:StringExact = StringConcat v3, v4
      Return v5

    Optimized HIR:
    fn copy@sample.rb:8:
    bb0():
      EntryPoint interpreter
      v1:BasicObject = GetLocal :x, l0, SP@4
      v2:StringExact = GuardType v1, StringExact
      v3:StringExact = StringCopy v2
      Return v3

    HIR
end

private def zjit_bad_string_dump : String
  <<-HIR
    Optimized HIR:
    fn bad_string@sample.rb:1:
    bb0():
      EntryPoint interpreter
      v1:String = GetLocal :x, l0, SP@4
      v2:StringExact = StringCopy v1
      Return v2

    HIR
end

private def zjit_const_and_array_dump : String
  <<-HIR
    Optimized HIR:
    fn values@sample.rb:1:
    bb0():
      EntryPoint interpreter
      v1:NilClass = Const Value(nil)
      v2:TrueClass = Const Value(true)
      v3:FalseClass = Const Value(false)
      v4:Fixnum = Const Value(7)
      v5:ArrayExact = NewArray v4
      v6:HashExact = NewHash
      v7:StringExact = Const Value(VALUE(0x100cb41d8))
      v8:StringExact = StringCopy v7
      v9:CInt64 = ArrayLength v5
      Return v5

    HIR
end

private def zjit_bad_const_and_array_dump : String
  <<-HIR
    Optimized HIR:
    fn bad_values@sample.rb:1:
    bb0():
      EntryPoint interpreter
      v1:Fixnum = Const Value(nil)
      v2:StringExact = Const Value(false)
      v3:ArrayExact = NewArray
      v4:HashExact = NewHash
      v5:Fixnum = ArrayLength v3
      Return v4

    HIR
end

private def zjit_bad_dump : String
  <<-HIR
    Optimized HIR:
    fn bad@sample.rb:1:
    bb0():
      EntryPoint interpreter
      v1:BasicObject = GetLocal :x, l0, SP@4
      v2:BasicObject = GetLocal :y, l0, SP@4
      v3:Fixnum = FixnumAdd v1, v2
      Return v3

    HIR
end

describe Tartan::Frontends::ZJIT do
  it "parses the functions, blocks and operands of a ZJIT dump" do
    functions = Tartan::Frontends::ZJIT::Parser.parse(zjit_sample_dump, "sample.hir")
    functions.map(&.name).should contain("add")
    functions.map(&.name).should contain("clamp")
    add = functions.find!(&.name.==("add"))
    add.file.should eq("sample.rb")
    add.source_line.should eq(1)
    add.blocks.size.should eq(1)
    guard = add.instructions.find! { |instruction| instruction.opcode == "GuardType" }
    guard.id.should eq("v3")
    guard.declared_type.should eq("Fixnum")
    guard.operands.should eq(["v1", "Fixnum"])
    add.instructions.map(&.opcode).should contain("FixnumAdd")
  end

  it "keeps branch targets and no-result instructions in the model" do
    functions = Tartan::Frontends::ZJIT::Parser.parse(zjit_sample_dump, "sample.hir")
    clamp = functions.find!(&.name.==("clamp"))
    branch = clamp.instructions.find! { |instruction| instruction.opcode == "IfFalse" }
    branch.id.should be_nil
    branch.operands.size.should eq(2)
    branch.operands.first.should eq("v5")
  end

  it "finds no type-rule candidates in a consistent dump" do
    report = Tartan::Frontends::ZJIT.audit_dump(zjit_sample_dump)
    report.functions.size.should eq(2)
    report.candidates.should be_empty
  end

  it "reports an unguarded Fixnum operation as a candidate with a repro" do
    report = Tartan::Frontends::ZJIT.audit_dump(zjit_bad_dump)
    report.candidates.size.should eq(2)
    candidate = report.candidates.first
    candidate.function.should eq("bad")
    candidate.opcode.should eq("FixnumAdd")
    candidate.message.should contain("expected Fixnum")
    candidate.repro.should contain("--zjit-dump-hir sample.rb")
  end

  it "reports an inconsistent result type as a candidate" do
    dump = zjit_bad_dump.sub("v3:Fixnum = FixnumAdd", "v3:String = FixnumAdd")
    report = Tartan::Frontends::ZJIT.audit_dump(dump)
    report.candidates.map(&.message).any?(&.includes?("yields Fixnum")).should be_true
  end

  it "accepts String operands in StringConcat and StringExact inputs in StringCopy" do
    report = Tartan::Frontends::ZJIT.audit_dump(zjit_string_dump)
    report.functions.size.should eq(2)
    report.candidates.should be_empty
  end

  it "accepts literal constants, fixed-result instructions and the ZJIT subtype chain" do
    report = Tartan::Frontends::ZJIT.audit_dump(zjit_const_and_array_dump)
    report.functions.size.should eq(1)
    report.candidates.should be_empty
  end

  it "reports mismatched Const literals and fixed result types" do
    report = Tartan::Frontends::ZJIT.audit_dump(zjit_bad_const_and_array_dump)
    messages = report.candidates.map(&.message)
    messages.any?(&.includes?("Const yields NilClass")).should be_true
    messages.any?(&.includes?("Const yields FalseClass")).should be_true
    messages.any?(&.includes?("ArrayLength yields CInt64")).should be_true
  end

  it "rejects a String operand in StringCopy" do
    report = Tartan::Frontends::ZJIT.audit_dump(zjit_bad_string_dump)
    report.candidates.size.should eq(1)
    report.candidates.first.opcode.should eq("StringCopy")
    report.candidates.first.message.should contain("expected StringExact")
  end

  it "rejects an empty dump" do
    expect_raises(Tartan::Frontends::ZJIT::ParseError, "no HIR functions") do
      Tartan::Frontends::ZJIT::Parser.parse("", "empty.hir")
    end
  end

  it "exposes parsed functions and candidates through zjit-audit json" do
    File.tempfile("tartan-zjit", ".hir") do |file|
      file.print zjit_bad_dump
      file.flush
      output = IO::Memory.new
      error = IO::Memory.new
      code = Tartan::CLI.run(["zjit-audit", "--format", "json", file.path], output, error)
      code.should eq(1)
      error.to_s.should be_empty
      json = JSON.parse(output.to_s)
      json["version"].as_i.should eq(1)
      json["functions"].as_a.first["name"].as_s.should eq("bad")
      json["candidates"].as_a.size.should eq(2)
      json["candidates"].as_a.first["repro"].as_s.should contain("--zjit-dump-hir")
    end
  end

  it "accepts a consistent dump through zjit-audit" do
    File.tempfile("tartan-zjit", ".hir") do |file|
      file.print zjit_sample_dump
      file.flush
      output = IO::Memory.new
      error = IO::Memory.new
      code = Tartan::CLI.run(["zjit-audit", file.path], output, error)
      code.should eq(0)
      error.to_s.should be_empty
      output.to_s.should contain("No ZJIT soundness candidates.")
    end
  end
end
