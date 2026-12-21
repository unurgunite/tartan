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

  it "encodes a narrowing branch as a narrow node" do
    is_a_branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::IsA,
      Tartan::IR::Var.new("x", Tartan::IR::Type::Top.new),
      Tartan::IR::Literal.new("yes"),
      Tartan::IR::Literal.new("no"),
      Tartan::IR::Type::StringTy.new,
    )
    Tartan::Backends::Lean4::SemanticIR.translate_expr(is_a_branch).should eq(
      "(Tartan.IR.Expr.narrow Tartan.NarrowKind.isA (Tartan.IR.Expr.var \"x\") (Tartan.Ty.stringTy) " +
      "(Tartan.IR.Expr.lit (Tartan.Ty.stringTy) none) (Tartan.IR.Expr.lit (Tartan.Ty.stringTy) none))"
    )

    is_nil_branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::IsNil,
      Tartan::IR::Var.new("x", Tartan::IR::Type::Top.new),
      Tartan::IR::Literal.new("nil"),
      Tartan::IR::Literal.new("value"),
    )
    Tartan::Backends::Lean4::SemanticIR.translate_expr(is_nil_branch).should eq(
      "(Tartan.IR.Expr.narrow Tartan.NarrowKind.isNil (Tartan.IR.Expr.var \"x\") (Tartan.Ty.nilTy) " +
      "(Tartan.IR.Expr.lit (Tartan.Ty.stringTy) none) (Tartan.IR.Expr.lit (Tartan.Ty.stringTy) none))"
    )
  end

  it "encodes opaque calls, reads and writes as effect nodes" do
    call = Tartan::IR::Call.new("Int32#+", [Tartan::IR::Literal.new(1)], semantic_ir_int_type)
    Tartan::Backends::Lean4::SemanticIR.translate_expr(call).should eq(
      "(Tartan.IR.Expr.effect \"call:Int32#+\" (Tartan.Ty.intTy))"
    )

    constant = Tartan::IR::ConstantRead.new("Limits", semantic_ir_int_type)
    Tartan::Backends::Lean4::SemanticIR.translate_expr(constant).should eq(
      "(Tartan.IR.Expr.effect \"const:Limits\" (Tartan.Ty.intTy))"
    )

    eq_literal = Tartan::IR::EqLiteral.new(Tartan::IR::Var.new("x", semantic_ir_int_type), 1)
    Tartan::Backends::Lean4::SemanticIR.translate_expr(eq_literal).should eq(
      "(Tartan.IR.Expr.effect \"eq-literal\" (Tartan.Ty.boolTy))"
    )
  end

  it "binds an opaque node in statement position to a generated local" do
    call = Tartan::IR::Call.new("Int32#+", [Tartan::IR::Literal.new(1)], semantic_ir_int_type)
    body = Tartan::IR::Seq.new([call, Tartan::IR::Literal.new(2)])

    Tartan::Backends::Lean4::SemanticIR.translate_expr(body).should eq(
      "(Tartan.IR.Expr.seq (Tartan.IR.Expr.assign \"#seq0\" " +
      "(Tartan.IR.Expr.effect \"call:Int32#+\" (Tartan.Ty.intTy))) (Tartan.IR.Expr.lit (Tartan.Ty.intTy) none))"
    )
  end

  it "refuses nodes outside the bridge" do
    non_bool_branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::Truthy,
      Tartan::IR::Var.new("flag", Tartan::IR::Type::Top.new),
      Tartan::IR::Literal.new("yes"),
      Tartan::IR::Literal.new("no"),
    )
    Tartan::Backends::Lean4::SemanticIR.translate_expr(non_bool_branch).should be_nil

    nested_call = Tartan::IR::Call.new(
      "Int32#+",
      [Tartan::IR::Call.new("Int32#-", [Tartan::IR::Literal.new(1)], semantic_ir_int_type)],
      semantic_ir_int_type,
    )
    Tartan::Backends::Lean4::SemanticIR.translate_expr(nested_call).should be_nil

    phi = Tartan::IR::Phi.new(
      "result",
      [Tartan::IR::Literal.new(1), Tartan::IR::Literal.new(2)],
    )
    Tartan::Backends::Lean4::SemanticIR.translate_expr(phi).should be_nil

    raise_of_call = Tartan::IR::Raise.new(
      Tartan::IR::Call.new(
        "Int32#+",
        [Tartan::IR::Call.new("Int32#-", [Tartan::IR::Literal.new(1)], semantic_ir_int_type)],
        semantic_ir_int_type,
      ),
    )
    Tartan::Backends::Lean4::SemanticIR.translate_expr(raise_of_call).should be_nil
  end

  it "encodes raises, rescues, loops and phis" do
    raise_expr = Tartan::IR::Raise.new(Tartan::IR::Literal.new("boom"))
    Tartan::Backends::Lean4::SemanticIR.translate_expr(raise_expr).should eq(
      "(Tartan.IR.Expr.raiseException (Tartan.IR.Expr.lit (Tartan.Ty.stringTy) none))"
    )

    rescue_expr = Tartan::IR::Rescue.new(
      Tartan::IR::Literal.new(1),
      Tartan::IR::Literal.new(2),
    )
    Tartan::Backends::Lean4::SemanticIR.translate_expr(rescue_expr).should eq(
      "(Tartan.IR.Expr.rescue (Tartan.IR.Expr.lit (Tartan.Ty.intTy) none) " +
      "(Tartan.IR.Expr.lit (Tartan.Ty.intTy) none))"
    )

    loop = Tartan::IR::Loop.new(Tartan::IR::Literal.new(true), Tartan::IR::Literal.new(1))
    Tartan::Backends::Lean4::SemanticIR.translate_expr(loop).should eq(
      "(Tartan.IR.Expr.loop (Tartan.IR.Expr.lit (Tartan.Ty.boolTy) (some true)) " +
      "(Tartan.IR.Expr.lit (Tartan.Ty.intTy) none))"
    )

    phi = Tartan::IR::Phi.new("result", [
      Tartan::IR::Var.new("left", semantic_ir_int_type),
      Tartan::IR::Var.new("right", semantic_ir_int_type),
    ])
    Tartan::Backends::Lean4::SemanticIR.translate_expr(phi).should eq(
      %((Tartan.IR.Expr.phi ["left", "right"] (Tartan.Ty.intTy)))
    )
  end

  it "refuses an early return whose continuation is outside the fragment" do
    branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::Truthy,
      Tartan::IR::Literal.new(true),
      Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
      Tartan::IR::Literal.new(nil),
    )
    nested_call = Tartan::IR::Call.new(
      "Int32#+",
      [Tartan::IR::Call.new("Int32#-", [Tartan::IR::Literal.new(1)], semantic_ir_int_type)],
      semantic_ir_int_type,
    )
    body = Tartan::IR::Seq.new([branch, nested_call])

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

  it "compiles a narrowing and an effect agreement theorem with Lean" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")
    narrow = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::IsA,
      Tartan::IR::Var.new("value", Tartan::IR::Type::Top.new),
      Tartan::IR::Literal.new("yes"),
      Tartan::IR::Literal.new("no"),
      Tartan::IR::Type::StringTy.new,
    )
    effect = Tartan::IR::Seq.new([
      Tartan::IR::Assign.new("label", Tartan::IR::Call.new("Int32#to_s", [] of Tartan::IR::Expr, Tartan::IR::Type::StringTy.new)),
      Tartan::IR::Var.new("label", Tartan::IR::Type::StringTy.new),
    ])
    [narrow, effect].each_with_index do |body, index|
      Tartan::Backends::Lean4::SemanticIR.translate(
        Tartan::IR::Method.new("pure", [] of Tartan::IR::Parameter, Tartan::IR::Type::StringTy.new, body)
      ).should_not be_nil
      lean = Tartan::Backends::Lean4::Emitter.new.emit(
        Tartan::IR::Method.new("pure#{index}", [] of Tartan::IR::Parameter, Tartan::IR::Type::StringTy.new, body)
      )
      path = File.join(Dir.tempdir, "tartan-bridge-#{Process.pid}-#{Random.rand(1_000_000)}.lean")
      File.write(path, lean)
      begin
        Tartan::Diagnostics::LeanRunner.run("lake", path, File.join(Dir.current, "lean")).success?.should be_true
      ensure
        File.delete(path) if File.exists?(path)
      end
    end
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
