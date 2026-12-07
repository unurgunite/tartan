require "../../spec_helper"

private def branch_trace : String
  span = Tartan::IR::SourceSpan.new("src/example.cr", 10, 2, 10, 8)
  subject = Tartan::IR::Var.new("x", Tartan::IR::Type::IntTy.new).with_span(span)
  branch = Tartan::IR::Branch.new(
    Tartan::IR::Predicate::IsA,
    subject,
    Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
    Tartan::IR::Return.new(Tartan::IR::Literal.new("no")),
    Tartan::IR::Type::IntTy.new,
  ).with_span(span)
  Tartan::Diagnostics::Tracer.trace(branch).join("\n")
end

describe Tartan::Diagnostics::Tracer do
  it "traces a branch with its source span and subject type" do
    trace = branch_trace

    trace.should contain("branch IsA Tartan.Ty.intTy at src/example.cr:10:2")
    trace.should contain("subject: Tartan.Ty.intTy")
    trace.should contain("then:")
    trace.should contain("else:")
  end

  it "traces calls and literals" do
    call = Tartan::IR::Call.new("foo", [Tartan::IR::Literal.new(1)], Tartan::IR::Type::StringTy.new)
    trace = Tartan::Diagnostics::Tracer.trace(Tartan::IR::Return.new(call)).join("\n")

    trace.should contain("return Tartan.Ty.stringTy")
    trace.should contain("call foo(1 args) -> Tartan.Ty.stringTy")
    trace.should contain("literal Tartan.Ty.intTy")
  end

  it "traces rescue and loop nodes" do
    rescue_node = Tartan::IR::Rescue.new(
      Tartan::IR::Literal.new(1),
      Tartan::IR::Literal.new(2),
    )
    loop_node = Tartan::IR::Loop.new(
      Tartan::IR::Literal.new(true),
      Tartan::IR::Literal.new(1),
    )

    Tartan::Diagnostics::Tracer.trace(rescue_node).join("\n").should contain("rescue")
    Tartan::Diagnostics::Tracer.trace(loop_node).join("\n").should contain("loop")
  end
end
