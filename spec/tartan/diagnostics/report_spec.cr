require "../../spec_helper"

private def diagnostic_report : Tartan::Diagnostics::Report
  diagnostic = Tartan::Diagnostics::Diagnostic.new(
    "lean.unsolved_goals",
    "error",
    "unsolved goals",
    "src/example.cr",
    10,
    2,
    "x : Ty\n⊢ P x",
    ["branch IsA"],
  )
  Tartan::Diagnostics::Report.new([diagnostic])
end

private def multi_goal_lean_output : String
  <<-TEXT
    generated.lean:4:18: error: Tactic `apply` failed: could not unify the conclusion
      case left
    ⊢ Tartan.Subtype Tartan.Ty.intTy Tartan.Ty.stringTy
    generated.lean:4:18: error: Tactic `apply` failed: could not unify the conclusion
      case right
    ⊢ Tartan.Subtype Tartan.Ty.intTy Tartan.Ty.floatTy
    TEXT
end

private def multi_message_report : Tartan::Diagnostics::Report
  method = Tartan::IR::Method.new(
    "multi",
    [] of Tartan::IR::Parameter,
    Tartan::IR::Type::IntTy.new,
    Tartan::IR::Literal.new(1),
    nil,
    Tartan::IR::SourceSpan.new("src/example.cr", 10, 2, 10, 8),
  )
  result = Tartan::Diagnostics::LeanResult.new(multi_goal_lean_output, "", false, 1)
  Tartan::Diagnostics::Report.new(
    Tartan::Diagnostics::Reporter.diagnostics_for(result, method, "generated.lean"),
  )
end

# Lean bails before it elaborates anything: the module could not be loaded, so
# the message is about the toolchain and not about the method.
it "reports a module that could not be reached as a toolchain error" do
  method = Tartan::IR::Method.new(
    "label",
    [] of Tartan::IR::Parameter,
    Tartan::IR::Type::StringTy.new,
    Tartan::IR::Literal.new("x"),
    nil,
    Tartan::IR::SourceSpan.new("src/example.cr", 1, 1, 1, 9),
  )
  result = Tartan::Diagnostics::LeanResult.new(
    "",
    "x.lean:1:0: error: unknown module prefix 'Tartan'\nNo directory 'Tartan' or file 'Tartan.olean'\n",
    false,
    1,
  )

  codes = Tartan::Diagnostics::Reporter.diagnostics_for(result, method, "x.lean").map(&.code)

  codes.should eq(["tartan.toolchain_error"])
end

describe Tartan::Diagnostics::Report do
  it "serializes the versioned JSON schema deterministically" do
    expected = %q({"version":3,"verdict":"refuted","diagnostics":[{"code":"lean.unsolved_goals","severity":"error","message":"unsolved goals","file":"src/example.cr","line":10,"column":2,"goal":"x : Ty\n⊢ P x","trace":["branch IsA"],"witness":null}],"hypotheses":[],"assumptions":[]})

    diagnostic_report.to_json.should eq(expected)
  end

  it "serializes an empty report" do
    Tartan::Diagnostics::Report.new.to_json.should eq(%q({"version":3,"verdict":"proven","diagnostics":[],"hypotheses":[],"assumptions":[]}))
  end

  it "renders text diagnostics" do
    text = diagnostic_report.to_text

    text.should contain("src/example.cr:10:2: error [lean.unsolved_goals] unsolved goals")
    text.should contain("  x : Ty")
    text.should contain("  ⊢ P x")
    text.should contain("  trace:\n    branch IsA")
  end

  it "returns exit code 0 for no errors" do
    Tartan::Diagnostics::Report.new.exit_code.should eq(0)
    warning = Tartan::Diagnostics::Diagnostic.new("lean.warning", "warning", "careful")
    Tartan::Diagnostics::Report.new([warning]).exit_code.should eq(0)
  end

  it "returns exit code 1 for a refuted Lean goal" do
    Tartan::Diagnostics::Report.new([Tartan::Diagnostics::Diagnostic.new("lean.error", "error", "boom")]).exit_code.should eq(1)
  end

  it "returns exit code 2 for a TARTAN error" do
    Tartan::Diagnostics::Report.new([Tartan::Diagnostics::Diagnostic.new("tartan.parse_error", "error", "bad")]).exit_code.should eq(2)
  end
  it "folds one header repeated for several goals into one diagnostic" do
    report = multi_message_report
    diagnostics = report.diagnostics

    diagnostics.size.should eq(1)
    diagnostics.first.message.should eq("Tactic `apply` failed: could not unify the conclusion")
    diagnostics.first.goal.to_s.should contain("case left")
    diagnostics.first.goal.to_s.should contain("case right")
    report.exit_code.should eq(1)
  end

  it "keeps distinct headers as separate diagnostics" do
    text = <<-TEXT
      generated.lean:1:0: warning: Variable name `x` is not explicitly referenced.
      generated.lean:2:0: error: Tactic `apply` failed
      generated.lean:3:0: warning: Variable name `y` is not explicitly referenced.
      TEXT
    method = Tartan::IR::Method.new("multi", [] of Tartan::IR::Parameter, Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
    result = Tartan::Diagnostics::LeanResult.new(text, "", false, 1)
    report = Tartan::Diagnostics::Report.new(
      Tartan::Diagnostics::Reporter.diagnostics_for(result, method, "generated.lean"),
    )

    report.diagnostics.map(&.code).should eq(["lean.warning", "lean.tactic_error", "lean.warning"])
    report.exit_code.should eq(1)
  end

  it "keeps different messages at one generated position" do
    text = <<-TEXT
      generated.lean:5:2: error: Type mismatch
        Nat
      generated.lean:5:2: error: Tactic `apply` failed
        could not unify
      TEXT
    method = Tartan::IR::Method.new("same", [] of Tartan::IR::Parameter, Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
    result = Tartan::Diagnostics::LeanResult.new(text, "", false, 1)
    report = Tartan::Diagnostics::Report.new(
      Tartan::Diagnostics::Reporter.diagnostics_for(result, method, "generated.lean"),
    )
    diagnostics = report.diagnostics

    diagnostics.map(&.message).should eq(["Type mismatch", "Tactic `apply` failed"])
    diagnostics.map(&.line).should eq([5, 5])
    diagnostics.map(&.column).should eq([2, 2])
  end

  it "folds repeated error texts when every message maps to one source span" do
    text = <<-TEXT
      generated.lean:5:2: error: Type mismatch
        Nat
      generated.lean:6:2: error: Type mismatch
        String
      generated.lean:4:9: warning: Variable name `x` is not explicitly referenced.
      TEXT
    method = Tartan::IR::Method.new(
      "same",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Literal.new(1),
      nil,
      Tartan::IR::SourceSpan.new("src/example.cr", 10, 2, 10, 8),
    )
    result = Tartan::Diagnostics::LeanResult.new(text, "", false, 1)
    report = Tartan::Diagnostics::Report.new(
      Tartan::Diagnostics::Reporter.diagnostics_for(result, method, "generated.lean"),
    )

    report.diagnostics.size.should eq(2)
    report.diagnostics.map(&.message).should eq(["Type mismatch", "Variable name `x` is not explicitly referenced."])
    report.diagnostics.map(&.file).to_set.should eq(Set{"src/example.cr"})
    report.exit_code.should eq(1)
  end
  it "keeps the goal of every folded error" do
    text = <<-TEXT
      generated.lean:4:8: error: unsolved goals
      ⊢ Subtype intTy stringTy
      generated.lean:7:8: error: unsolved goals
      ⊢ Subtype intTy floatTy
      TEXT
    method = Tartan::IR::Method.new(
      "fold",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Literal.new(1),
      nil,
      Tartan::IR::SourceSpan.new("src/example.cr", 10, 2, 10, 8),
    )
    result = Tartan::Diagnostics::LeanResult.new(text, "", false, 1)
    report = Tartan::Diagnostics::Report.new(
      Tartan::Diagnostics::Reporter.diagnostics_for(result, method, "generated.lean"),
    )
    diagnostics = report.diagnostics

    diagnostics.size.should eq(1)
    diagnostics.first.goal.to_s.should contain("⊢ Subtype intTy stringTy")
    diagnostics.first.goal.to_s.should contain("⊢ Subtype intTy floatTy")
  end

  it "reports a conditional verdict when premises stay open" do
    hypothesis = Tartan::IR::Hypothesis.new(
      "crystal",
      "String#frobnicate",
      "String#frobnicate -> Tartan.Ty.top",
      %(Tartan.CallTyping "String#frobnicate" Tartan.Ty.top),
    )
    report = Tartan::Diagnostics::Report.new([] of Tartan::Diagnostics::Diagnostic, [hypothesis])

    report.verdict.to_token.should eq("conditional")
    report.exit_code.should eq(0)
    report.to_json.should contain(%("verdict":"conditional"))
    report.to_json.should contain(hypothesis.id)
    report.to_text.should contain("Verdict: conditional (1 open premise)")
    report.to_text.should contain("assumes String#frobnicate")
  end

  it "reports a cutoff verdict for an execution limit" do
    report = Tartan::Diagnostics::Report.new(
      [Tartan::Diagnostics::Diagnostic.new("tartan.unsupported_subtyping", "error", "no rule")],
    )

    report.verdict.to_token.should eq("cutoff")
    report.exit_code.should eq(2)
  end

  it "reports a refuted verdict for a rejected goal" do
    report = Tartan::Diagnostics::Report.new(
      [Tartan::Diagnostics::Diagnostic.new("lean.type_mismatch", "error", "Type mismatch")],
    )

    report.verdict.to_token.should eq("refuted")
    report.exit_code.should eq(1)
  end

  it "does not fold warnings that share their text" do
    text = <<-TEXT
      generated.lean:2:9: warning: Variable name `x` is not explicitly referenced.
      generated.lean:5:9: warning: Variable name `x` is not explicitly referenced.
      TEXT
    method = Tartan::IR::Method.new(
      "warn",
      [] of Tartan::IR::Parameter,
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Literal.new(1),
      nil,
      Tartan::IR::SourceSpan.new("src/example.cr", 10, 2, 10, 8),
    )
    result = Tartan::Diagnostics::LeanResult.new(text, "", true, 0)
    report = Tartan::Diagnostics::Report.new(
      Tartan::Diagnostics::Reporter.diagnostics_for(result, method, "generated.lean"),
    )

    report.diagnostics.size.should eq(2)
    report.exit_code.should eq(0)
  end
end
