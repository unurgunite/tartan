require "../../spec_helper"

private def tartan_vacuous_method : Tartan::IR::Method
  Tartan::IR::Method.new("opaque", [] of Tartan::IR::Parameter, Tartan::IR::Type::Top.new, Tartan::IR::Literal.new(nil))
end

private def tartan_typed_method : Tartan::IR::Method
  Tartan::IR::Method.new("label", [] of Tartan::IR::Parameter, Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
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
end
