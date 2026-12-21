require "../spec_helper"
require "../support/fidelity_harness"
require "file_utils"

private def mutation_with_temp_dir(&)
  dir = File.join(Dir.tempdir, "tartan-mutation-#{Process.pid}-#{Random.rand(1_000_000)}")
  Dir.mkdir_p(dir)
  yield dir
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

private def mutation_cruby_dir : String
  File.expand_path("../fixtures/cruby_c", __DIR__)
end

private def mutation_declarations(json : String) : Tartan::Contracts::Declarations::Set
  Tartan::Contracts::Declarations.from_json(json)
end

describe "mutation self-tests" do
  it "refutes a wrong declared return instead of proving it" do
    source = "class Wrong\n  def value : Int32\n    \"text\"\n  end\nend\n"
    outcome = Tartan::Verify.source(source, "wrong.cr", lake: nil)
    entry = outcome.entries.first
    entry.report.verdict.should eq(Tartan::Diagnostics::Verdict::Refuted)
    entry.report.exit_code.should eq(1)
    entry.report.diagnostics.map(&.code).should contain("tartan.refuted_obligation")
  end

  it "refutes a declaration whose parameter or return type is falsified" do
    source = "class Decl\n  def echo(value)\n    value\n  end\nend\n"
    declarations = mutation_declarations(%({"schema_version":1,"source":"rbs","source_version":"test","methods":[{"owner":"Decl","method":"echo","class_method":false,"params":[{"name":"value","type":"String","kind":"required"}],"return_type":"Integer"}]}))
    outcome = Tartan::Verify.source(source, "decl.rb", declarations, lake: nil)
    entry = outcome.entries.first
    entry.report.verdict.should eq(Tartan::Diagnostics::Verdict::Refuted)
    entry.report.exit_code.should eq(1)
    entry.method.try(&.params.first.type.normalize.to_lean).should eq("Tartan.Ty.stringTy")
  end

  it "rejects corrupted IR JSON with a mismatched id" do
    method = Tartan::IR::Method.new("value", [] of Tartan::IR::Parameter, Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
    json = Tartan::IR::Serializer.dump_method(method)
    corrupted = json.sub(/"id":"[0-9a-f]+"/, %("id":"0000000000000000000000000000000000000000000000000000000000000000"))
    expect_raises(ArgumentError, /id/) do
      Tartan::IR::Serializer.load_method(corrupted)
    end
  end

  it "rejects a tampered certificate module" do
    mutation_with_temp_dir do |root|
      method = Tartan::IR::Method.new("counter", [] of Tartan::IR::Parameter, Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
      emitter = Tartan::Backends::Lean4::Emitter.new
      tcb = Tartan::Certificate::Tcb.new(
        "0.2.7", "crystal", "leanprover/lean4:v4.36.0", "abc",
        Tartan::Certificate::Tcb.core_sha256("."),
        Tartan::Certificate::Tcb.contracts_sha256(".", "crystal"),
      )
      diagnostics = [] of Tartan::Diagnostics::Diagnostic
      hypotheses = [] of Tartan::IR::Hypothesis
      report = Tartan::Diagnostics::Report.new(diagnostics, hypotheses, Tartan::Diagnostics::Verdict::Proven)
      bundle = Tartan::Certificate.build(method, report, emitter.emit(method), [] of String, tcb)
      dir = Tartan::Certificate::Store.write(bundle, root)
      File.write(File.join(dir, "Module.lean"), File.read(File.join(dir, "Module.lean")) + "\n-- tampered\n")

      checker = Tartan::Certificate::Checker.new(dir)
      checker.check.should be_false
      checker.problems.any?(&.includes?("Lean module digest mismatch")).should be_true
    end
  end

  it "catches a removed branch and a dropped call in the fidelity outline" do
    original = Tartan::Frontends::Ruby::Frontend.translate(<<-RUBY, "mutation.rb")
      class Sample
        def check(value)
          if value.is_a?(Integer)
            1 + 2
          else
            "text"
          end
        end
      end
      RUBY
    expected = [
      "method Sample#check params=[value:top] return=int|string inferred=int|string",
      "  branch isa test=int",
      "      call Int32#+ -> int",
    ]
    Tartan::SpecSupport::FidelityHarness.missing(original, expected).should be_empty

    removed_branch = "class Sample\n  def check(value)\n    \"text\"\n  end\nend\n"
    Tartan::SpecSupport::FidelityHarness.missing(
      Tartan::Frontends::Ruby::Frontend.translate(removed_branch, "mutation.rb"),
      expected,
    ).should contain("  branch isa test=int")

    dropped_call = "class Sample\n  def check(value)\n    if value.is_a?(Integer)\n      1\n    else\n      \"text\"\n    end\n  end\nend\n"
    Tartan::SpecSupport::FidelityHarness.missing(
      Tartan::Frontends::Ruby::Frontend.translate(dropped_call, "mutation.rb"),
      expected,
    ).should contain("      call Int32#+ -> int")
  end

  it "catches c-audit guard mutations with exact findings and spans" do
    mutation_with_temp_dir do |dir|
      path = File.join(dir, "mutated.c")
      File.write(path, <<-C)
        #include "ruby_stub.h"
        VALUE removed_guard(VALUE v) {
          return LONG2NUM(RARRAY_LEN(v));
        }
        VALUE negated_guard(VALUE v) {
          if (!RB_TYPE_P(v, T_ARRAY)) {
            return LONG2NUM(RARRAY_LEN(v));
          }
          return 0;
        }
        VALUE moved_access(VALUE v) {
          if (RB_TYPE_P(v, T_ARRAY)) {
            LONG2NUM(RARRAY_LEN(v));
          }
          return LONG2NUM(RARRAY_LEN(v));
        }
        C
      report = Tartan::Frontends::CrubyC.audit_file(path, [mutation_cruby_dir])
      report.findings.size.should eq(3)
      findings = report.findings.map { |finding| {finding.function, finding.operation, finding.span.file, finding.span.start_line} }
      findings.should contain({"removed_guard", "RARRAY_LEN", path, 3})
      findings.should contain({"negated_guard", "RARRAY_LEN", path, 7})
      findings.should contain({"moved_access", "RARRAY_LEN", path, 15})
    end
  end

  it "reports one ZJIT candidate after deleting a GuardType" do
    original = <<-HIR
      Optimized HIR:
      fn guarded@sample.rb:1:
      bb0():
        EntryPoint interpreter
        v1:BasicObject = GetLocal :x, l0, SP@4
        v2:BasicObject = GetLocal :y, l0, SP@4
        v3:Fixnum = GuardType v1, Fixnum
        v4:Fixnum = GuardType v2, Fixnum
        v5:Fixnum = FixnumAdd v3, v4
        Return v5

      HIR
    mutated = original.sub("  v4:Fixnum = GuardType v2, Fixnum\n", "  v4:BasicObject = GetLocal :y, l0, SP@4\n")
    original_report = Tartan::Frontends::ZJIT.audit_dump(original)
    original_report.candidates.should be_empty
    mutated_report = Tartan::Frontends::ZJIT.audit_dump(mutated)
    mutated_report.candidates.size.should eq(1)
    candidate = mutated_report.candidates.first
    candidate.opcode.should eq("FixnumAdd")
    candidate.message.should contain("expected Fixnum")
  end

  it "diagnoses unsupported converter syntax without widening it to untyped" do
    result = Tartan::Contracts::Converter.convert_source("class Bad\n  def value: () -> (Integer & String)\nend\n", "bad.rbs")
    result.signatures.should be_empty
    result.diagnostics.size.should eq(1)
    result.diagnostics.first.message.should contain("intersection types are not supported")
    result.document.should_not contain("untyped")
  end

  it "agrees with itself on repeated verification and translation" do
    source = "class Stable\n  def value : Int32\n    \"text\"\n  end\nend\n"
    first = Tartan::Verify.source(source, "stable.cr", lake: nil)
    second = Tartan::Verify.source(source, "stable.cr", lake: nil)
    first.exit_code.should eq(second.exit_code)
    first.entries.map(&.report.verdict.to_token).should eq(second.entries.map(&.report.verdict.to_token))
    Tartan::SpecSupport::FidelityHarness.outline(Tartan::Frontends.translate(source, "stable.cr")).should eq(
      Tartan::SpecSupport::FidelityHarness.outline(Tartan::Frontends.translate(source, "stable.cr")),
    )
  end
end
