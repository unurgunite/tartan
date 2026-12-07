require "../../spec_helper"

describe Tartan::Diagnostics::LeanOutput do
  it "parses a type mismatch" do
    messages = Tartan::Diagnostics::LeanOutput.parse(<<-TEXT)
      generated.lean:3:0: error: Type mismatch
        Ty.intTy
      has type
        Ty
      but is expected to have type
        Prop
      TEXT

    messages.size.should eq(1)
    messages.first.code.should eq("lean.type_mismatch")
    messages.first.file.should eq("generated.lean")
    messages.first.line.should eq(3)
    messages.first.column.should eq(0)
    messages.first.goal.should be_nil
  end

  it "parses unsolved goals and keeps the goal context" do
    messages = Tartan::Diagnostics::LeanOutput.parse(<<-TEXT)
      generated.lean:7:2: error: unsolved goals
      x : Tartan.Ty
      h : Tartan.Subtype x Tartan.Ty.intTy
      ⊢ Tartan.Subtype x Tartan.Ty.stringTy
      TEXT

    message = messages.first
    message.code.should eq("lean.unsolved_goals")
    message.goal.to_s.should contain("x : Tartan.Ty")
    message.goal.to_s.should contain("⊢ Tartan.Subtype x Tartan.Ty.stringTy")
  end

  it "parses tactic errors" do
    messages = Tartan::Diagnostics::LeanOutput.parse(<<-TEXT)
      generated.lean:9:4: error: tactic 'apply' failed, failed to unify
        Tartan.Subtype x Tartan.Ty.intTy
      with
        Tartan.Subtype x Tartan.Ty.stringTy
      TEXT

    messages.first.code.should eq("lean.tactic_error")
  end

  it "parses warnings" do
    messages = Tartan::Diagnostics::LeanOutput.parse(<<-TEXT)
      generated.lean:1:1: warning: declaration uses 'sorry'
      TEXT

    messages.first.severity.should eq("warning")
    messages.first.code.should eq("lean.warning")
  end

  it "parses timeouts" do
    messages = Tartan::Diagnostics::LeanOutput.parse(<<-TEXT)
      generated.lean:1:1: error: maximum heartbeats exceeded
      TEXT

    messages.first.code.should eq("lean.timeout")
  end

  it "parses messages without a file position" do
    messages = Tartan::Diagnostics::LeanOutput.parse("error: unknown module prefix 'Tartan'")

    messages.first.file.should be_nil
    messages.first.line.should be_nil
    messages.first.code.should eq("lean.error")
  end

  it "parses several messages" do
    messages = Tartan::Diagnostics::LeanOutput.parse(<<-TEXT)
      generated.lean:1:0: error: first
      generated.lean:2:0: warning: second
      TEXT

    messages.map(&.message).should eq(["first", "second"])
  end

  it "drops Lean source excerpts from the goal" do
    messages = Tartan::Diagnostics::LeanOutput.parse(<<-TEXT)
      generated.lean:5:2: error: Type mismatch
        4 │   exact broken
          │         ^^^^^^
      has type
        Nat
      but is expected to have type
        String
      TEXT

    messages.size.should eq(1)
    messages.first.detail.should contain("has type")
    messages.first.detail.should_not contain("^^^^^^")
  end

  it "compares headers" do
    first = Tartan::Diagnostics::LeanOutput.parse("generated.lean:1:0: error: broken").first
    same = Tartan::Diagnostics::LeanOutput.parse("generated.lean:1:0: error: broken").first
    other = Tartan::Diagnostics::LeanOutput.parse("generated.lean:2:0: error: broken").first

    first.same_header?(same).should be_true
    first.same_header?(other).should be_false
  end

  it "returns nothing for empty output" do
    Tartan::Diagnostics::LeanOutput.parse("").should be_empty
  end
end
