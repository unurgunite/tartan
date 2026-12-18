require "../../spec_helper"
require "file_utils"

private def tartan_vacuous_method : Tartan::IR::Method
  Tartan::IR::Method.new("opaque", [] of Tartan::IR::Parameter, Tartan::IR::Type::Top.new, Tartan::IR::Literal.new(nil))
end

private def tartan_typed_method : Tartan::IR::Method
  Tartan::IR::Method.new("label", [] of Tartan::IR::Parameter, Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
end

# A premise the translator derived from the caller's own declared type, which is
# exactly the goal it is used to prove.
private def tartan_restating_method : Tartan::IR::Method
  hypothesis = Tartan::IR::Hypothesis.new(
    "ruby",
    "helper",
    "helper -> Tartan.Ty.stringTy",
    %(Tartan.CallTyping "helper" (Tartan.Ty.stringTy)),
  )
  Tartan::IR::Method.new(
    "label",
    [] of Tartan::IR::Parameter,
    Tartan::IR::Type::StringTy.new,
    Tartan::IR::Literal.new("x"),
    hypotheses: [hypothesis],
  )
end

# Same shape, but the type came from a contract rather than from the goal.
private def tartan_contract_method : Tartan::IR::Method
  hypothesis = Tartan::IR::Hypothesis.new(
    "ruby",
    "String#size",
    "String#size() -> Tartan.Ty.intTy",
    %(Tartan.CallTyping "String#size" (Tartan.Ty.intTy)),
  )
  Tartan::IR::Method.new(
    "label",
    [] of Tartan::IR::Parameter,
    Tartan::IR::Type::StringTy.new,
    Tartan::IR::Literal.new("x"),
    hypotheses: [hypothesis],
  )
end

# One real assumption is enough: not every premise has to restate the goal.
private def tartan_mixed_method : Tartan::IR::Method
  restating = Tartan::IR::Hypothesis.new(
    "ruby",
    "helper",
    "helper -> Tartan.Ty.stringTy",
    %(Tartan.CallTyping "helper" (Tartan.Ty.stringTy)),
  )
  constant = Tartan::IR::Hypothesis.new(
    "ruby",
    "MAX_SIZE",
    "constant MAX_SIZE -> Tartan.Ty.intTy",
    %(Tartan.ConstantValue "MAX_SIZE" (Tartan.Ty.intTy)),
  )
  Tartan::IR::Method.new(
    "label",
    [] of Tartan::IR::Parameter,
    Tartan::IR::Type::StringTy.new,
    Tartan::IR::Literal.new("x"),
    hypotheses: [restating, constant],
  )
end

describe Tartan::Diagnostics::Verifier do
  it "recognises a goal of Top" do
    Tartan::Diagnostics::Verifier.vacuous?(tartan_vacuous_method).should be_true
    Tartan::Diagnostics::Verifier.vacuous?(tartan_typed_method).should be_false
  end

  # `Top` is above every type, so `Subtype x top` holds however wrong the method
  # is. Proving it would count as coverage without checking anything.
  it "reports a goal of Top as a cutoff without starting Lean" do
    outcome = Tartan::Diagnostics::Verifier.verify_detailed(tartan_vacuous_method, "lake-does-not-exist")

    outcome.report.verdict.should eq(Tartan::Diagnostics::Verdict::Cutoff)
    outcome.report.exit_code.should eq(2)
    outcome.report.diagnostics.map(&.code).should eq(["tartan.vacuous_goal"])
    outcome.result.success?.should be_false
  end

  it "recognises premises that only restate the goal" do
    Tartan::Diagnostics::Verifier.tautological?(tartan_restating_method).should be_true
    Tartan::Diagnostics::Verifier.tautological?(tartan_contract_method).should be_false
    Tartan::Diagnostics::Verifier.tautological?(tartan_mixed_method).should be_false
    Tartan::Diagnostics::Verifier.tautological?(tartan_typed_method).should be_false
  end

  # "If this call returns what I promised, then I return it" is true but empty.
  it "reports premises that restate the goal as a cutoff without starting Lean" do
    outcome = Tartan::Diagnostics::Verifier.verify_detailed(tartan_restating_method, "lake-does-not-exist")

    outcome.report.verdict.should eq(Tartan::Diagnostics::Verdict::Cutoff)
    outcome.report.exit_code.should eq(2)
    outcome.report.diagnostics.map(&.code).should eq(["tartan.tautological_premises"])
    outcome.result.success?.should be_false
  end

  # A directory without a lakefile has no toolchain to run and no Tartan
  # library to import, so lake would spend the deadline downloading a Lean
  # release instead of proving anything.
  it "reports a workspace without a Lean project without starting lake" do
    workspace = File.tempname("tartan-no-project")
    Dir.mkdir_p(workspace)
    begin
      outcome = Tartan::Diagnostics::Verifier.verify_detailed(tartan_typed_method, "lake-does-not-exist", workspace)

      outcome.report.verdict.should eq(Tartan::Diagnostics::Verdict::Cutoff)
      outcome.report.exit_code.should eq(2)
      outcome.report.diagnostics.map(&.code).should eq(["tartan.toolchain_error"])
      outcome.report.diagnostics.first.message.should contain("no Lean project")
      outcome.report.diagnostics.first.message.should contain(workspace)
      outcome.result.success?.should be_false
    ensure
      FileUtils.rm_rf(workspace)
    end
  end
end
