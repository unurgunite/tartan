require "../../../spec_helper"

private def source_agreement_method(path : String) : Tartan::IR::Method
  result = Tartan::Frontends.translate(File.read(path), path)
  result.methods.first
end

private def source_agreement_lean(path : String) : String
  method = source_agreement_method(path)
  Tartan::Backends::Lean4::SemanticExpr.translate(method).should_not be_nil
  Tartan::Backends::Lean4::SemanticIR.translate(method).should_not be_nil
  Tartan::Backends::Lean4::Emitter.new.emit(method)
end

private def source_agreement_compiles?(path : String) : Bool
  lean = source_agreement_lean(path)
  file = File.join(Dir.tempdir, "tartan-agrees-#{Process.pid}-#{Random.rand(1_000_000)}.lean")
  File.write(file, lean)
  begin
    Tartan::Diagnostics::LeanRunner.run("lake", file, File.join(Dir.current, "lean")).success?
  ensure
    File.delete(file) if File.exists?(file)
  end
end

describe "source-level agreement fixtures" do
  it "lowers the synthetic Ruby let form from source to a letE agreement" do
    lean = source_agreement_lean("spec/fixtures/agrees/let_form.rb")
    lean.should contain("Tartan.Expr.letE \"value\"")
    lean.should contain("Tartan.IR.Expr.seq (Tartan.IR.Expr.assign \"value\"")
    lean.should contain("theorem let_form_agrees : let_form_expr = Tartan.IR.lower let_form_ir := rfl")
  end

  it "lowers the synthetic Ruby return form from source to a ret agreement" do
    lean = source_agreement_lean("spec/fixtures/agrees/return_form.rb")
    lean.should contain("Tartan.Expr.ret")
    lean.should contain("Tartan.IR.Expr.ret")
    lean.should contain("theorem return_form_agrees : return_form_expr = Tartan.IR.lower return_form_ir := rfl")
  end

  it "lowers the synthetic Crystal branch form from source to an ite agreement" do
    lean = source_agreement_lean("spec/fixtures/agrees/ite_form.cr")
    lean.should contain("Tartan.Expr.ite")
    lean.should contain("Tartan.IR.Expr.ite")
    lean.should contain("theorem ite_form_agrees : ite_form_expr = Tartan.IR.lower ite_form_ir := rfl")
  end

  it "lowers the synthetic Crystal variable form from source to a var agreement" do
    lean = source_agreement_lean("spec/fixtures/agrees/var_form.cr")
    lean.should contain("Tartan.Expr.var \"value\"")
    lean.should contain("Tartan.IR.Expr.var \"value\"")
    lean.should contain("theorem var_form_agrees : var_form_expr = Tartan.IR.lower var_form_ir := rfl")
  end

  it "normalizes a synthetic early return into an ite with a ret arm" do
    lean = source_agreement_lean("spec/fixtures/agrees/early_return.cr")
    lean.should contain("Tartan.Expr.ite")
    lean.should contain("Tartan.Expr.ret")
    lean.should contain("theorem early_return_agrees : early_return_expr = Tartan.IR.lower early_return_ir := rfl")
  end

  it "normalizes nested early returns into nested ite terms" do
    lean = source_agreement_lean("spec/fixtures/agrees/nested_early_return.cr")
    lean.should contain("Tartan.Expr.ite")
    lean.should contain("Tartan.Expr.ret")
    lean.should contain("theorem nested_return_agrees : nested_return_expr = Tartan.IR.lower nested_return_ir := rfl")
  end

  it "lowers a synthetic Ruby is_a branch to a narrowing agreement" do
    lean = source_agreement_lean("spec/fixtures/agrees/narrow_form.rb")
    lean.should contain("Tartan.Expr.narrow Tartan.NarrowKind.isA")
    lean.should contain("(Tartan.Ty.stringTy)")
    lean.should contain("theorem narrow_form_agrees : narrow_form_expr = Tartan.IR.lower narrow_form_ir := rfl")
  end

  it "lowers a synthetic Crystal assignment of a call to an effect agreement" do
    lean = source_agreement_lean("spec/fixtures/agrees/effect_form.cr")
    lean.should contain("Tartan.Expr.effect \"call:Int32#to_s\"")
    lean.should contain("Tartan.IR.Expr.effect \"call:Int32#to_s\"")
    lean.should contain("theorem effect_form_agrees : effect_form_expr = Tartan.IR.lower effect_form_ir := rfl")
  end

  it "lowers a synthetic Ruby rescue to a rescue agreement" do
    lean = source_agreement_lean("spec/fixtures/agrees/rescue_form.rb")
    lean.should contain("Tartan.Expr.rescue")
    lean.should contain("Tartan.IR.Expr.rescue")
    lean.should contain("theorem rescue_form_agrees : rescue_form_expr = Tartan.IR.lower rescue_form_ir := rfl")
  end

  it "lowers a synthetic Crystal loop to a loop agreement" do
    lean = source_agreement_lean("spec/fixtures/agrees/loop_form.cr")
    lean.should contain("Tartan.Expr.loop")
    lean.should contain("Tartan.IR.Expr.loop")
    lean.should contain("theorem loop_form_agrees : loop_form_expr = Tartan.IR.lower loop_form_ir := rfl")
  end

  it "lowers a synthetic Crystal phi to a named effect agreement" do
    lean = source_agreement_lean("spec/fixtures/agrees/phi_form.cr")
    lean.should contain(%(Tartan.IR.Expr.phi ["value", "other"]))
    lean.should contain(%(Tartan.Expr.effect "phi"))
    lean.should contain("theorem phi_form_agrees : phi_form_expr = Tartan.IR.lower phi_form_ir := rfl")
  end

  it "compiles the agreement theorem for every source fixture" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")
    %w[let_form.rb return_form.rb ite_form.cr var_form.cr early_return.cr nested_early_return.cr narrow_form.rb effect_form.cr rescue_form.rb loop_form.cr phi_form.cr].each do |name|
      source_agreement_compiles?(File.join("spec/fixtures/agrees", name)).should be_true
    end
  end
end
