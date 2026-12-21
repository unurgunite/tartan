require "../../../spec_helper"

# Every IR expression class has exactly one recorded bridge outcome. A class added
# to the IR without a decision here fails the first example below.
BRIDGE_CLASS_OUTCOMES : Hash(Tartan::IR::Expr.class, Symbol) = {
  Tartan::IR::Literal      => :compiled,
  Tartan::IR::Var          => :compiled,
  Tartan::IR::Assign       => :compiled,
  Tartan::IR::Branch       => :compiled,
  Tartan::IR::Seq          => :compiled,
  Tartan::IR::Return       => :compiled,
  Tartan::IR::Call         => :hypothesized,
  Tartan::IR::EqLiteral    => :hypothesized,
  Tartan::IR::RespondsTo   => :hypothesized,
  Tartan::IR::IvarRead     => :hypothesized,
  Tartan::IR::IvarWrite    => :hypothesized,
  Tartan::IR::GlobalRead   => :hypothesized,
  Tartan::IR::GlobalWrite  => :hypothesized,
  Tartan::IR::ConstantRead => :hypothesized,
  Tartan::IR::Raise        => :compiled,
  Tartan::IR::Rescue       => :compiled,
  Tartan::IR::Loop         => :compiled,
  Tartan::IR::Phi          => :hypothesized,
}

private def bridge_list(*exprs : Tartan::IR::Expr) : Array(Tartan::IR::Expr)
  list = [] of Tartan::IR::Expr
  exprs.each { |expr| list << expr }
  list
end

private def bridge_int
  Tartan::IR::Type::IntTy.new
end

private def bridge_programs : Hash(Tartan::IR::Expr.class, Array(Tartan::IR::Expr))
  int = bridge_int
  {
    Tartan::IR::Literal => bridge_list(Tartan::IR::Literal.new(1)),
    Tartan::IR::Var     => bridge_list(Tartan::IR::Var.new("x", int)),
    Tartan::IR::Assign  => bridge_list(Tartan::IR::Seq.new([
      Tartan::IR::Assign.new("x", Tartan::IR::Literal.new(1)),
      Tartan::IR::Var.new("x", int),
    ])),
    Tartan::IR::Branch => bridge_list(
      Tartan::IR::Branch.new(
        Tartan::IR::Predicate::Truthy,
        Tartan::IR::Var.new("flag", Tartan::IR::Type::BoolTy.new),
        Tartan::IR::Literal.new(1),
        Tartan::IR::Literal.new(0),
      ),
      Tartan::IR::Branch.new(
        Tartan::IR::Predicate::IsA,
        Tartan::IR::Var.new("value", Tartan::IR::Type::Top.new),
        Tartan::IR::Literal.new("text"),
        Tartan::IR::Literal.new("other"),
        Tartan::IR::Type::StringTy.new,
      ),
      Tartan::IR::Branch.new(
        Tartan::IR::Predicate::IsNil,
        Tartan::IR::Var.new("value", Tartan::IR::Type::Top.new),
        Tartan::IR::Literal.new("none"),
        Tartan::IR::Literal.new("value"),
      ),
    ),
    Tartan::IR::Seq => bridge_list(Tartan::IR::Seq.new([
      Tartan::IR::Assign.new("x", Tartan::IR::Literal.new(1)),
      Tartan::IR::Var.new("x", int),
    ])),
    Tartan::IR::Return     => bridge_list(Tartan::IR::Return.new(Tartan::IR::Literal.new(1))),
    Tartan::IR::Call       => bridge_list(Tartan::IR::Call.new("Int32#+", [Tartan::IR::Literal.new(1)], int)),
    Tartan::IR::EqLiteral  => bridge_list(Tartan::IR::EqLiteral.new(Tartan::IR::Var.new("x", int), 1)),
    Tartan::IR::RespondsTo => bridge_list(
      Tartan::IR::RespondsTo.new(Tartan::IR::Var.new("x", Tartan::IR::Type::Top.new), "to_s")
    ),
    Tartan::IR::IvarRead     => bridge_list(Tartan::IR::IvarRead.new("@count", int)),
    Tartan::IR::IvarWrite    => bridge_list(Tartan::IR::IvarWrite.new("@count", Tartan::IR::Literal.new(1))),
    Tartan::IR::GlobalRead   => bridge_list(Tartan::IR::GlobalRead.new("$total", int)),
    Tartan::IR::GlobalWrite  => bridge_list(Tartan::IR::GlobalWrite.new("$total", Tartan::IR::Literal.new(1))),
    Tartan::IR::ConstantRead => bridge_list(Tartan::IR::ConstantRead.new("Limits", int)),
    Tartan::IR::Raise        => bridge_list(Tartan::IR::Raise.new(Tartan::IR::Literal.new("boom"))),
    Tartan::IR::Rescue       => bridge_list(Tartan::IR::Rescue.new(Tartan::IR::Literal.new(1), Tartan::IR::Literal.new(2))),
    Tartan::IR::Loop         => bridge_list(Tartan::IR::Loop.new(Tartan::IR::Literal.new(true), Tartan::IR::Literal.new(1))),
    Tartan::IR::Phi          => bridge_list(Tartan::IR::Phi.new("result", [
      Tartan::IR::Var.new("left", int),
      Tartan::IR::Var.new("right", int),
    ])),
  }
end

private def bridge_outcome_recorded?(klass : Tartan::IR::Expr.class) : Bool
  !BRIDGE_CLASS_OUTCOMES[klass]?.nil?
end

private def bridge_program_recorded?(klass : Tartan::IR::Expr.class) : Bool
  !bridge_programs[klass]?.nil?
end

private def bridge_outcome(term : String?) : Symbol
  return :refused if term.nil?

  term.includes?("Expr.effect") ? :hypothesized : :compiled
end

describe Tartan::Backends::Lean4::BridgeNode do
  it "records an outcome and a program for every IR expression class" do
    {% for subclass in Tartan::IR::Expr.all_subclasses %}
      klass = {{ subclass }}
      bridge_outcome_recorded?(klass).should be_true
      bridge_program_recorded?(klass).should be_true
    {% end %}
    BRIDGE_CLASS_OUTCOMES.size.should be >= 18
  end

  it "encodes every recorded program to its declared outcome in both encoders" do
    bridge_programs.each do |klass, programs|
      programs.each do |program|
        expr_term = Tartan::Backends::Lean4::SemanticExpr.translate_expr(program)
        ir_term = Tartan::Backends::Lean4::SemanticIR.translate_expr(program)
        (expr_term.nil?).should eq(ir_term.nil?)
        bridge_outcome(expr_term).should eq(BRIDGE_CLASS_OUTCOMES[klass])
      end
    end
  end
end
