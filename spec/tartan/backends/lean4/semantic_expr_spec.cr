require "../../../spec_helper"

private def semantic_int_type
  Tartan::IR::Type::IntTy.new
end

private def semantic_bool_type
  Tartan::IR::Type::BoolTy.new
end

private def semantic_method(body : Tartan::IR::Expr, return_type : Tartan::IR::Type) : Tartan::IR::Method
  Tartan::IR::Method.new("pure", [] of Tartan::IR::Parameter, return_type, body)
end

describe Tartan::Backends::Lean4::SemanticExpr do
  it "translates literals with their boolean payload" do
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(Tartan::IR::Literal.new(1)).should eq(
      "(Tartan.Expr.lit (Tartan.Ty.intTy) none)"
    )
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(Tartan::IR::Literal.new(true)).should eq(
      "(Tartan.Expr.lit (Tartan.Ty.boolTy) (some true))"
    )
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(Tartan::IR::Literal.new(false)).should eq(
      "(Tartan.Expr.lit (Tartan.Ty.boolTy) (some false))"
    )
  end

  it "translates an assignment sequence into a let expression" do
    body = Tartan::IR::Seq.new([
      Tartan::IR::Assign.new("x", Tartan::IR::Literal.new(1)),
      Tartan::IR::Var.new("x", semantic_int_type),
    ])

    Tartan::Backends::Lean4::SemanticExpr.translate_expr(body).should eq(
      %((Tartan.Expr.letE "x" (Tartan.Expr.lit (Tartan.Ty.intTy) none) (Tartan.Expr.var "x")))
    )
  end

  it "nests consecutive assignments right to left" do
    body = Tartan::IR::Seq.new([
      Tartan::IR::Assign.new("x", Tartan::IR::Literal.new(1)),
      Tartan::IR::Assign.new("y", Tartan::IR::Literal.new(true)),
      Tartan::IR::Var.new("y", semantic_bool_type),
    ])

    Tartan::Backends::Lean4::SemanticExpr.translate_expr(body).should eq(
      "(Tartan.Expr.letE \"x\" (Tartan.Expr.lit (Tartan.Ty.intTy) none) " +
      "(Tartan.Expr.letE \"y\" (Tartan.Expr.lit (Tartan.Ty.boolTy) (some true)) (Tartan.Expr.var \"y\")))"
    )
  end

  it "translates a return and a boolean branch" do
    returned = Tartan::IR::Return.new(Tartan::IR::Var.new("x", semantic_int_type))
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(returned).should eq(
      %((Tartan.Expr.ret (Tartan.Expr.var "x")))
    )

    branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::Truthy,
      Tartan::IR::Var.new("flag", semantic_bool_type),
      Tartan::IR::Literal.new("yes"),
      Tartan::IR::Literal.new("no"),
    )
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(branch).should eq(
      "(Tartan.Expr.ite (Tartan.Expr.var \"flag\") " +
      "(Tartan.Expr.lit (Tartan.Ty.stringTy) none) (Tartan.Expr.lit (Tartan.Ty.stringTy) none))"
    )
  end

  it "translates a narrowing branch into a narrow node" do
    is_a_branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::IsA,
      Tartan::IR::Var.new("x", Tartan::IR::Type::Top.new),
      Tartan::IR::Literal.new("yes"),
      Tartan::IR::Literal.new("no"),
      Tartan::IR::Type::StringTy.new,
    )
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(is_a_branch).should eq(
      "(Tartan.Expr.narrow Tartan.NarrowKind.isA (Tartan.Expr.var \"x\") (Tartan.Ty.stringTy) " +
      "(Tartan.Expr.lit (Tartan.Ty.stringTy) none) (Tartan.Expr.lit (Tartan.Ty.stringTy) none))"
    )

    nilable = Tartan::IR::Type::Union.new([
      Tartan::IR::Type::NilTy.new,
      Tartan::IR::Type::StringTy.new,
    ])
    is_nil_branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::IsNil,
      Tartan::IR::Var.new("x", nilable),
      Tartan::IR::Literal.new("nil"),
      Tartan::IR::Literal.new("value"),
    )
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(is_nil_branch).should eq(
      "(Tartan.Expr.narrow Tartan.NarrowKind.isNil (Tartan.Expr.var \"x\") (Tartan.Ty.nilTy) " +
      "(Tartan.Expr.lit (Tartan.Ty.stringTy) none) (Tartan.Expr.lit (Tartan.Ty.stringTy) none))"
    )
  end

  it "translates opaque calls, reads and writes into effect nodes" do
    call = Tartan::IR::Call.new("Int32#+", [Tartan::IR::Literal.new(1)], semantic_int_type)
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(call).should eq(
      "(Tartan.Expr.effect \"call:Int32#+\" (Tartan.Ty.intTy))"
    )

    ivar = Tartan::IR::IvarRead.new("@count", semantic_int_type)
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(ivar).should eq(
      "(Tartan.Expr.effect \"ivar:@count\" (Tartan.Ty.intTy))"
    )

    write = Tartan::IR::GlobalWrite.new("$total", Tartan::IR::Literal.new(1))
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(write).should eq(
      "(Tartan.Expr.effect \"global-write:$total\" (Tartan.Ty.intTy))"
    )
  end

  it "binds an opaque node in statement position to a generated local" do
    call = Tartan::IR::Call.new("Int32#+", [Tartan::IR::Literal.new(1)], semantic_int_type)
    body = Tartan::IR::Seq.new([call, Tartan::IR::Literal.new(2)])

    Tartan::Backends::Lean4::SemanticExpr.translate_expr(body).should eq(
      "(Tartan.Expr.letE \"#seq0\" (Tartan.Expr.effect \"call:Int32#+\" (Tartan.Ty.intTy)) " +
      "(Tartan.Expr.lit (Tartan.Ty.intTy) none))"
    )
  end

  it "refuses nodes outside the bridge" do
    non_bool_branch = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::Truthy,
      Tartan::IR::Var.new("flag", Tartan::IR::Type::Top.new),
      Tartan::IR::Literal.new("yes"),
      Tartan::IR::Literal.new("no"),
    )
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(non_bool_branch).should be_nil

    narrowed_call = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::IsA,
      Tartan::IR::Call.new("Object#value", [] of Tartan::IR::Expr, Tartan::IR::Type::Top.new),
      Tartan::IR::Literal.new("yes"),
      Tartan::IR::Literal.new("no"),
      Tartan::IR::Type::StringTy.new,
    )
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(narrowed_call).should be_nil

    nested_call = Tartan::IR::Call.new(
      "Int32#+",
      [Tartan::IR::Call.new("Int32#-", [Tartan::IR::Literal.new(1)], semantic_int_type)],
      semantic_int_type,
    )
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(nested_call).should be_nil

    literal_phi = Tartan::IR::Phi.new(
      "result",
      [Tartan::IR::Literal.new(1), Tartan::IR::Literal.new(2)],
    )
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(literal_phi).should be_nil

    loop = Tartan::IR::Loop.new(
      Tartan::IR::Literal.new(true),
      Tartan::IR::Call.new(
        "Int32#+",
        [Tartan::IR::Call.new("Int32#-", [Tartan::IR::Literal.new(1)], semantic_int_type)],
        semantic_int_type,
      ),
    )
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(loop).should be_nil
  end

  it "encodes raises, rescues, loops and phis" do
    raise_expr = Tartan::IR::Raise.new(Tartan::IR::Literal.new("boom"))
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(raise_expr).should eq(
      "(Tartan.Expr.raiseException (Tartan.Expr.lit (Tartan.Ty.stringTy) none))"
    )

    rescue_expr = Tartan::IR::Rescue.new(
      Tartan::IR::Literal.new(1),
      Tartan::IR::Literal.new(2),
    )
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(rescue_expr).should eq(
      "(Tartan.Expr.rescue (Tartan.Expr.lit (Tartan.Ty.intTy) none) " +
      "(Tartan.Expr.lit (Tartan.Ty.intTy) none))"
    )

    loop = Tartan::IR::Loop.new(Tartan::IR::Literal.new(true), Tartan::IR::Literal.new(1))
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(loop).should eq(
      "(Tartan.Expr.loop (Tartan.Expr.lit (Tartan.Ty.boolTy) (some true)) " +
      "(Tartan.Expr.lit (Tartan.Ty.intTy) none))"
    )

    phi = Tartan::IR::Phi.new("result", [
      Tartan::IR::Var.new("left", semantic_int_type),
      Tartan::IR::Var.new("right", semantic_int_type),
    ])
    Tartan::Backends::Lean4::SemanticExpr.translate_expr(phi).should eq(
      %((Tartan.Expr.effect "phi" (Tartan.Ty.intTy)))
    )
  end

  it "emits a semantic expression definition for a pure method" do
    method = semantic_method(
      Tartan::IR::Return.new(Tartan::IR::Var.new("x", semantic_int_type)),
      semantic_int_type,
    )
    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)

    lean.should contain("import Tartan.IR")
    lean.should contain("def pure_expr : Tartan.Expr :=")
    lean.should contain(%((Tartan.Expr.ret (Tartan.Expr.var "x"))))
  end

  it "omits the semantic expression for a method outside the pure fragment" do
    method = semantic_method(
      Tartan::IR::Phi.new("result", [Tartan::IR::Literal.new(1), Tartan::IR::Literal.new(2)]),
      semantic_int_type,
    )
    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)

    lean.should_not contain("import Tartan.IR")
    lean.should_not contain("_expr : Tartan.Expr")
  end

  it "compiles the emitted semantic expression with Lean" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")
    body = Tartan::IR::Return.new(Tartan::IR::Seq.new([
      Tartan::IR::Assign.new("x", Tartan::IR::Literal.new(1)),
      Tartan::IR::Var.new("x", semantic_int_type),
    ]))
    method = semantic_method(body, semantic_int_type)
    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)
    path = File.join(Dir.tempdir, "tartan-semantic-expr-#{Process.pid}-#{Random.rand(1_000_000)}.lean")
    File.write(path, lean)

    Tartan::Diagnostics::LeanRunner.run("lake", path, File.join(Dir.current, "lean")).success?.should be_true
  end
end
