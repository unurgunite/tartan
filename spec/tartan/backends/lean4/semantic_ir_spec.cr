require "../../../spec_helper"
require "../../../support/emitter_golden_fixtures"

private def semantic_ir_int_type
  Tartan::IR::Type::IntTy.new
end

private def semantic_ir_bool_type
  Tartan::IR::Type::BoolTy.new
end

private def semantic_ir_method(body : Tartan::IR::Expr, return_type : Tartan::IR::Type) : Tartan::IR::Method
  Tartan::IR::Method.new("pure", [] of Tartan::IR::Parameter, return_type, body)
end

describe Tartan::Backends::Lean4::SemanticIR do
  it "encodes literals with their boolean payload" do
    Tartan::Backends::Lean4::SemanticIR.translate_expr(Tartan::IR::Literal.new(1)).should eq(
      "(Tartan.IR.Expr.lit (Tartan.Ty.intTy) none)"
    )
    Tartan::Backends::Lean4::SemanticIR.translate_expr(Tartan::IR::Literal.new(true)).should eq(
      "(Tartan.IR.Expr.lit (Tartan.Ty.boolTy) (some true))"
    )
  end

  it "encodes assignment sequences as nested seq terms" do
    body = Tartan::IR::Seq.new([
      Tartan::IR::Assign.new("x", Tartan::IR::Literal.new(1)),
      Tartan::IR::Assign.new("y", Tartan::IR::Literal.new(true)),
      Tartan::IR::Var.new("y", semantic_ir_bool_type),
    ])

    Tartan::Backends::Lean4::SemanticIR.translate_expr(body).should eq(
      "(Tartan.IR.Expr.seq (Tartan.IR.Expr.assign \"x\" (Tartan.IR.Expr.lit (Tartan.Ty.intTy) none)) " +
      "(Tartan.IR.Expr.seq (Tartan.IR.Expr.assign \"y\" (Tartan.IR.Expr.lit (Tartan.Ty.boolTy) (some true))) " +
      "(Tartan.IR.Expr.var \"y\")))"
    )
  end

  it "encodes a return and a boolean branch" do
    returned = Tartan::IR::Return.new(Tartan::IR::Var.new("x", semantic_ir_int_type))
    Tartan::Backends::Lean4::SemanticIR.translate_expr(returned).should eq(
      %((Tartan.IR.Expr.ret (Tartan.IR.Expr.var "x")))
    )

    branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::Truthy,
      Tartan::IR::Var.new("flag", semantic_ir_bool_type),
      Tartan::IR::Literal.new("yes"),
      Tartan::IR::Literal.new("no"),
    )
    Tartan::Backends::Lean4::SemanticIR.translate_expr(branch).should eq(
      "(Tartan.IR.Expr.ite (Tartan.IR.Expr.var \"flag\") " +
      "(Tartan.IR.Expr.lit (Tartan.Ty.stringTy) none) (Tartan.IR.Expr.lit (Tartan.Ty.stringTy) none))"
    )
  end

  it "refuses branches and calls outside the pure fragment" do
    non_bool_branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::Truthy,
      Tartan::IR::Var.new("flag", Tartan::IR::Type::Top.new),
      Tartan::IR::Literal.new("yes"),
      Tartan::IR::Literal.new("no"),
    )
    Tartan::Backends::Lean4::SemanticIR.translate_expr(non_bool_branch).should be_nil

    is_a_branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::IsA,
      Tartan::IR::Var.new("x", Tartan::IR::Type::Top.new),
      Tartan::IR::Literal.new("yes"),
      Tartan::IR::Literal.new("no"),
      Tartan::IR::Type::StringTy.new,
    )
    Tartan::Backends::Lean4::SemanticIR.translate_expr(is_a_branch).should be_nil

    call = Tartan::IR::Call.new("Int32#+", [Tartan::IR::Literal.new(1)], semantic_ir_int_type)
    Tartan::Backends::Lean4::SemanticIR.translate_expr(call).should be_nil

    raise_expr = Tartan::IR::Raise.new(Tartan::IR::Literal.new("boom"))
    Tartan::Backends::Lean4::SemanticIR.translate_expr(raise_expr).should be_nil
  end

  it "refuses an early return whose continuation is outside the fragment" do
    branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::Truthy,
      Tartan::IR::Literal.new(true),
      Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
      Tartan::IR::Literal.new(nil),
    )
    call = Tartan::IR::Call.new("Int32#+", [Tartan::IR::Literal.new(1)], semantic_ir_int_type)
    body = Tartan::IR::Seq.new([branch, call])

    Tartan::Backends::Lean4::SemanticExpr.translate_expr(body).should be_nil
    Tartan::Backends::Lean4::SemanticIR.translate_expr(body).should be_nil
  end

  it "encodes every golden method that the semantic encoder lowers" do
    Tartan::SpecSupport::EmitterGoldenFixtures.all.each do |_stem, method|
      next unless Tartan::Backends::Lean4::SemanticExpr.translate(method)

      Tartan::Backends::Lean4::SemanticIR.translate(method).should_not be_nil
    end
  end

  it "emits the IR term and the agreement theorem for a pure method" do
    method = semantic_ir_method(
      Tartan::IR::Return.new(Tartan::IR::Var.new("x", semantic_ir_int_type)),
      semantic_ir_int_type,
    )
    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)

    lean.should contain("def pure_ir : Tartan.IR.Expr :=")
    lean.should contain("theorem pure_agrees : pure_expr = Tartan.IR.lower pure_ir := rfl")
  end

  it "compiles the emitted agreement theorem with Lean" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")
    body = Tartan::IR::Return.new(Tartan::IR::Seq.new([
      Tartan::IR::Assign.new("x", Tartan::IR::Literal.new(1)),
      Tartan::IR::Var.new("x", semantic_ir_int_type),
    ]))
    method = semantic_ir_method(body, semantic_ir_int_type)
    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)
    path = File.join(Dir.tempdir, "tartan-semantic-ir-#{Process.pid}-#{Random.rand(1_000_000)}.lean")
    File.write(path, lean)

    Tartan::Diagnostics::LeanRunner.run("lake", path, File.join(Dir.current, "lean")).success?.should be_true
  end

  it "rejects a drifted semantic term" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")
    method = semantic_ir_method(
      Tartan::IR::Return.new(Tartan::IR::Var.new("x", semantic_ir_int_type)),
      semantic_ir_int_type,
    )
    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)
    drifted = lean.sub(%(Tartan.Expr.var "x"), %(Tartan.Expr.var "y"))
    path = File.join(Dir.tempdir, "tartan-semantic-ir-drift-#{Process.pid}-#{Random.rand(1_000_000)}.lean")
    File.write(path, drifted)

    Tartan::Diagnostics::LeanRunner.run("lake", path, File.join(Dir.current, "lean")).success?.should be_false
  end
end
