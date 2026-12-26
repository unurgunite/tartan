require "../../spec_helper"

private def cruby_fixture(name : String) : String
  File.expand_path("../../fixtures/cruby_c/#{name}", __DIR__)
end

private def cruby_audit(name : String) : Tartan::Frontends::CrubyC::Report
  dir = File.dirname(cruby_fixture(name))
  Tartan::Frontends::CrubyC.audit_file(cruby_fixture(name), [dir])
end

describe Tartan::Frontends::CrubyC do
  it "accepts an array access guarded by RB_TYPE_P" do
    report = cruby_audit("safe.c")
    report.findings.should be_empty
    report.files.first.functions.map(&.name).should contain("safe_array")
  end

  it "accepts a string access guarded by Check_Type" do
    report = cruby_audit("safe.c")
    report.findings.should be_empty
    report.files.first.functions.map(&.name).should contain("safe_string")
  end

  it "reports an array access without a preceding type check" do
    report = cruby_audit("unsafe.c")
    report.findings.size.should eq(2)
    finding = report.findings.find!(&.operation.==("RARRAY_LEN"))
    finding.function.should eq("unsafe_array")
    finding.message.should contain("RB_TYPE_P or Check_Type")
  end

  it "keeps the source span of the missing check" do
    finding = cruby_audit("unsafe.c").findings.first
    finding.span.file.should end_with("unsafe.c")
    finding.span.start_line.should be > 1
  end

  it "recognizes the uppercase accessors from CRuby headers" do
    report = cruby_audit("inline_accessors.c")
    report.findings.size.should eq(4)
    report.findings.map(&.operation).sort!.should eq(["RARRAY_LEN", "RARRAY_PTR", "RSTRING_LEN", "RSTRING_PTR"])
  end

  it "keeps rb_check_type and StringValue guards and RSTRING_GETMEM accesses" do
    report = cruby_audit("real_guards.c")
    findings = report.findings.map { |finding| {finding.function, finding.operation, finding.variable} }
    findings.should eq([
      {"unguarded_getmem", "RSTRING_PTR", "value"},
      {"unguarded_getmem", "RSTRING_LEN", "value"},
    ])
    [
      "guarded_after_check", "guarded_after_string_value", "rb_type_equality", "ternary_guard",
      "constant_p_guard", "factory_assignment", "factory_declaration", "statement_guard_in_switch",
    ].each do |name|
      report.files.first.functions.find!(&.name.==(name)).findings.should be_empty
    end
  end

  it "reports a file with no readable function as a cutoff" do
    path = File.join(Dir.tempdir, "tartan-cruby-empty-#{Process.pid}.c")
    File.write(path, "int only_a_prototype(long value);\n")
    report = Tartan::Frontends::CrubyC.audit_file(path)
    report.files.first.cutoffs.should_not be_empty
    report.files.first.cutoffs.first.reason.to_token.should eq("cutoff.unsupported_syntax")
  ensure
    File.delete(path) if path && File.exists?(path)
  end
  it "reports findings through the c-audit command" do
    dir = File.dirname(cruby_fixture("unsafe.c"))
    output = IO::Memory.new
    error = IO::Memory.new
    code = Tartan::CLI.run(["c-audit", "--include", dir, "--format", "json", cruby_fixture("unsafe.c")], output, error)
    code.should eq(1)
    error.to_s.should be_empty
    JSON.parse(output.to_s)["findings"].as_a.size.should eq(2)
  end
  it "translates C functions into Top methods with finding cutoffs" do
    result = Tartan::Frontends.translate_file(cruby_fixture("unsafe.c"))
    result.methods.map(&.name).should eq(["unsafe_array", "unsafe_string"])
    result.cutoffs.size.should eq(2)
    result.methods.first.return_type.normalize.to_lean.should eq("Tartan.Ty.top")
  end
  it "parses a real CRuby subset and records unsupported statements as cutoffs" do
    report = cruby_audit("cruby_subset.c")
    functions = report.files.first.functions.map(&.name)
    functions.should contain("rb_ary_length")
    functions.should contain("rb_str_length")
    functions.should contain("rb_hash_size")
    functions.should contain("rb_num2long")
    functions.should contain("vm_check_if_namespace")
    report.findings.map(&.function).should contain("rb_ary_length")
    report.files.first.cutoffs.map(&.symbol).should contain("rb_num2long")
    report.files.first.cutoffs.first.message.should contain("GotoStmt")
  end
  it "tracks guards through negated conditions, early returns and loops" do
    report = Tartan::Frontends::CrubyC.audit_file(cruby_fixture("control_flow.c"), [File.dirname(cruby_fixture("control_flow.c"))])
    functions = report.files.first.functions
    findings = report.findings.map(&.function)
    findings.should_not contain("early_return")
    findings.should contain("negated_guard")
    findings.should_not contain("while_guard")
    findings.should_not contain("while_condition_guard")
    findings.should contain("do_while_unguarded")
    findings.should_not contain("for_condition_guard")
    functions.size.should eq(6)
  end

  it "links C functions to RBS-derived declarations" do
    declarations = Tartan::Contracts::Declarations.load(cruby_fixture("core.json"))
    report = Tartan::Frontends::CrubyC.audit_file(cruby_fixture("safe.c"), [File.dirname(cruby_fixture("safe.c"))], declarations)
    safe_array = report.files.first.functions.find!(&.name.==("safe_array"))
    safe_array.contract.try(&.return_type.to_lean).should eq("Tartan.Ty.intTy")
    safe_array.contract.try(&.params.first.type.to_lean).should eq("Tartan.Ty.top")
  end

  it "uses linked declarations when translating the C frontend" do
    declarations = Tartan::Contracts::Declarations.load(cruby_fixture("core.json"))
    result = Tartan::Frontends.translate_file(cruby_fixture("unsafe.c"), declarations)
    array = result.methods.find!(&.name.==("unsafe_array"))
    string = result.methods.find!(&.name.==("unsafe_string"))
    array.return_type.normalize.to_lean.should eq("Tartan.Ty.intTy")
    array.params.first.type.normalize.to_lean.should contain("Array")
    string.return_type.normalize.to_lean.should eq("Tartan.Ty.top")
  end

  it "exposes linked declarations in c-audit json" do
    output = IO::Memory.new
    error = IO::Memory.new
    args = ["c-audit", "--include", File.dirname(cruby_fixture("safe.c")), "--declarations", cruby_fixture("core.json"), "--format", "json", cruby_fixture("safe.c")]
    code = Tartan::CLI.run(args, output, error)
    code.should eq(0)
    functions = JSON.parse(output.to_s)["functions"].as_a
    functions.find! { |function| function["name"].as_s == "safe_array" }["contract"].as_s.should eq("Tartan.Ty.intTy")
  end

  it "ignores a declaration whose parameter count does not match the C function" do
    declarations = Tartan::Contracts::Declarations.load(cruby_fixture("mismatched.json"))
    report = Tartan::Frontends::CrubyC.audit_file(cruby_fixture("safe.c"), [File.dirname(cruby_fixture("safe.c"))], declarations)
    safe_array = report.files.first.functions.find!(&.name.==("safe_array"))
    safe_array.contract.should be_nil
    result = Tartan::Frontends.translate_file(cruby_fixture("safe.c"), declarations)
    result.methods.find!(&.name.==("safe_array")).return_type.normalize.to_lean.should eq("Tartan.Ty.top")
  end
end
