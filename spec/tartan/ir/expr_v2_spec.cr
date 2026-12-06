require "../../spec_helper"

describe Tartan::IR::Expr do
  int = Tartan::IR::Type::IntTy.new

  it "types and combines phi inputs" do
    call = Tartan::IR::Call.new("load", [] of Tartan::IR::Expr, int, Tartan::IR::Purity::Stateful)
    phi = Tartan::IR::Phi.new("merged", [
      Tartan::IR::Literal.new(1),
      Tartan::IR::Literal.new("x"),
      Tartan::IR::Return.new(call),
    ])

    phi.static_type.normalize.should be_a(Tartan::IR::Type::Union)
    phi.purity.should eq(Tartan::IR::Purity::Stateful)
  end

  it "requires at least one phi input" do
    expect_raises(ArgumentError) do
      Tartan::IR::Phi.new("merged", [] of Tartan::IR::Expr)
    end
  end

  it "types eq_literal as bool and keeps subject purity" do
    subject = Tartan::IR::Call.new("read", [] of Tartan::IR::Expr, int, Tartan::IR::Purity::ReadOnly)
    node = Tartan::IR::EqLiteral.new(subject, 1)

    node.static_type.should be_a(Tartan::IR::Type::BoolTy)
    node.purity.should eq(Tartan::IR::Purity::ReadOnly)
  end

  it "classifies responds_to as a read" do
    node = Tartan::IR::RespondsTo.new(Tartan::IR::Literal.new("x"), "to_s")

    node.static_type.should be_a(Tartan::IR::Type::BoolTy)
    node.purity.should eq(Tartan::IR::Purity::ReadOnly)
  end

  it "classifies instance variable reads and writes" do
    read = Tartan::IR::IvarRead.new("@value", int)
    write = Tartan::IR::IvarWrite.new("@value", Tartan::IR::Literal.new(1))

    read.static_type.should eq(int)
    read.purity.should eq(Tartan::IR::Purity::ReadOnly)
    write.static_type.should eq(int)
    write.purity.should eq(Tartan::IR::Purity::Stateful)
  end

  it "types raise as bot and classifies it as stateful" do
    node = Tartan::IR::Raise.new(Tartan::IR::Literal.new("boom"))

    node.static_type.should be_a(Tartan::IR::Type::Bot)
    node.purity.should eq(Tartan::IR::Purity::Stateful)
  end

  it "unions rescue body types and classifies rescue as stateful" do
    node = Tartan::IR::Rescue.new(
      Tartan::IR::Literal.new(1),
      Tartan::IR::Literal.new("fallback"),
      Tartan::IR::Type::Top.new,
      "error",
    )

    node.static_type.normalize.should be_a(Tartan::IR::Type::Union)
    node.purity.should eq(Tartan::IR::Purity::Stateful)
  end

  it "adds nil to a loop type and keeps body purity" do
    node = Tartan::IR::Loop.new(
      Tartan::IR::Literal.new(true),
      Tartan::IR::IvarWrite.new("@value", Tartan::IR::Literal.new(1)),
    )

    members = node.static_type.normalize.as(Tartan::IR::Type::Union).members
    members.any?(Tartan::IR::Type::NilTy).should be_true
    node.purity.should eq(Tartan::IR::Purity::Stateful)
  end

  it "attaches source spans" do
    span = Tartan::IR::SourceSpan.new("sample.cr", 2, 3, 2, 9)
    node = Tartan::IR::Literal.new(1).with_span(span)

    node.span.should eq(span)
  end

  it "rejects invalid source spans" do
    expect_raises(ArgumentError) do
      Tartan::IR::SourceSpan.new("sample.cr", 0, 1, 1, 1)
    end
    expect_raises(ArgumentError) do
      Tartan::IR::SourceSpan.new("sample.cr", 2, 5, 2, 4)
    end
  end
end
