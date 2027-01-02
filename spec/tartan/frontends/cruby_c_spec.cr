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
      {"non_string_result", "RSTRING_LEN", "length"},
      {"wrong_string_guard", "RSTRING_LEN", "value"},
      {"wrong_array_guard", "RARRAY_LEN", "value"},
    ])
    wrong = report.findings.find! { |finding| finding.function == "wrong_string_guard" }
    wrong.message.should contain("guarded as array, not string")
    [
      "guarded_after_check", "guarded_after_string_value", "rb_type_equality", "ternary_guard",
      "constant_p_guard", "factory_assignment", "factory_declaration", "statement_guard_in_switch",
      "factory_family",
    ].each do |name|
      report.files.first.functions.find!(&.name.==(name)).findings.should be_empty
    end
  end

  it "classifies Ruby C API string families and rejects other VALUE results" do
    parser = Tartan::Frontends::CrubyC::Parser
    %w[
      rb_str_new rb_str_new_cstr rb_str_buf_new rb_str_dup rb_str_substr rb_str_plus
      rb_str_times rb_str_format rb_str_to_str rb_str_to_interned_str rb_str_drop_bytes
      rb_str_inspect rb_str_dump rb_str_succ rb_str_tmp_new rb_str_resurrect rb_str_scrub
      rb_str_encode rb_str_export rb_str_conv_enc rb_str_ellipsize rb_str_cat rb_str_buf_cat
      rb_str_buf_append rb_str_append rb_str_concat rb_str_replace rb_str_resize rb_str_freeze
      rb_str_locktmp rb_str_unlocktmp rb_str_vcatf rb_usascii_str_new rb_utf8_str_new
      rb_enc_str_new rb_enc_str_buf_cat rb_enc_uint_chr rb_external_str_new rb_locale_str_new
      rb_filesystem_str_new rb_sprintf rb_vsprintf rb_enc_sprintf rb_enc_vsprintf rb_f_sprintf
      rb_obj_as_string rb_any_to_s rb_id2str rb_sym2str rb_sym_to_s rb_interned_str
      rb_enc_interned_str rb_inspect rb_ary_to_s rb_big2str rb_fix2str rb_econv_str_convert
    ].each do |name|
      parser.string_factory?(name).should be_true, "#{name} should be a string factory"
    end
    %w[
      rb_str_equal rb_str_intern rb_str_length rb_str_split rb_str_to_inum rb_str2inum
      rb_check_string_type rb_string_value rb_check_symbol_cstr rb_eval_string rb_exc_new_str
      rb_reg_new_str rb_require_string rb_to_symbol rb_str_capacity rb_str_cmp rb_str_set_len
    ].each do |name|
      parser.string_factory?(name).should be_false, "#{name} should not be a string factory"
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
  it "parses a real CRuby subset and walks goto labels without inventing guards" do
    report = cruby_audit("cruby_subset.c")
    functions = report.files.first.functions.map(&.name)
    functions.should contain("rb_ary_length")
    functions.should contain("rb_str_length")
    functions.should contain("rb_hash_size")
    functions.should contain("rb_num2long")
    functions.should contain("vm_check_if_namespace")
    report.findings.map(&.function).should contain("rb_ary_length")
    report.files.first.cutoffs.should be_empty
  end

  it "joins path facts at goto labels and reports the access after a conflicting join" do
    report = cruby_audit("goto_guard.c")
    report.findings.map(&.function).should eq(["after_goto", "backward_goto"])
    report.findings.first.message.should contain("RSTRING_LEN on v")
    # `guarded_forward_goto` reaches `done` through a guarded goto and through
    # the fallthrough after the `if`; the join drops the conflicting facts and
    # the access before the label stays guarded.
    report.files.first.cutoffs.should be_empty
    report.files.first.functions.find!(&.name.==("guarded_forward_goto")).findings.should be_empty
  end

  it "keeps facts common to every forward goto join and drops conflicting ones" do
    report = cruby_audit("goto_joins.c")
    findings = report.findings.map { |finding| {finding.function, finding.operation, finding.variable} }
    findings.should eq([{"forward_goto_join_drops_guard", "RSTRING_LEN", "v"}])
    report.files.first.cutoffs.should be_empty
    functions = report.files.first.functions
    kept = functions.find!(&.name.==("forward_goto_join_keeps_guard"))
    kept.findings.should be_empty
    kept.accesses.first.facts.map { |fact| {fact.variable, fact.type, fact.positive?} }.should eq([{"v", "string", true}])
    dropped = functions.find!(&.name.==("forward_goto_join_drops_guard"))
    dropped.accesses.first.facts.should be_empty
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

  it "uses switch type labels as guards for the switched variable" do
    report = cruby_audit("switch_guards.c")
    findings = report.findings.map { |finding| {finding.function, finding.operation} }
    findings.should eq([
      {"switch_wrong_branch", "RARRAY_LEN"},
      {"switch_default_access", "RSTRING_LEN"},
      {"switch_guard_does_not_leak", "RSTRING_LEN"},
      {"switch_fallthrough", "RARRAY_LEN"},
      {"switch_after_break", "RSTRING_LEN"},
    ])
    wrong = report.findings.find! { |finding| finding.function == "switch_wrong_branch" }
    wrong.message.should contain("guarded as string, not array")
    cutoff = report.files.first.cutoffs.first
    cutoff.message.should contain("fallthrough into a case label")
    cutoff.span.try(&.start_line).should eq(59)
  end

  it "keeps a guard that holds on every arm of a join and drops one that holds on a single arm" do
    report = cruby_audit("cfg_joins.c")
    findings = report.findings.map { |finding| {finding.function, finding.operation, finding.variable} }
    findings.should eq([
      {"join_one_arm_guard", "RSTRING_LEN", "v"},
      {"loop_writes_guard", "RSTRING_LEN", "v"},
    ])
    functions = report.files.first.functions
    both = functions.find!(&.name.==("join_both_arms_guard"))
    both.findings.should be_empty
    both.accesses.first.facts.map { |fact| {fact.variable, fact.type, fact.positive?} }.should eq([{"v", "string", true}])
    one = functions.find!(&.name.==("join_one_arm_guard"))
    one.accesses.first.facts.should be_empty
    kept = functions.find!(&.name.==("loop_keeps_guard"))
    kept.findings.should be_empty
    kept.accesses.first.facts.map(&.type).should eq(["string"])
    label = functions.find!(&.name.==("label_all_guarded"))
    label.findings.should be_empty
    label.accesses.first.facts.map(&.type).should eq(["string"])
    cutoff = report.files.first.cutoffs.first
    cutoff.symbol.should eq("loop_writes_guard")
    cutoff.message.should contain("v is string")
  end

  it "drops facts on pointer, array, field and pointer-argument writes" do
    report = cruby_audit("path_writes.c")
    findings = report.findings.map { |finding| {finding.function, finding.operation, finding.variable} }
    findings.should eq([
      {"pointer_write", "RSTRING_LEN", "v"},
      {"array_element_write", "RSTRING_LEN", "v"},
      {"field_write", "RSTRING_LEN", "payload->value"},
      {"field_mismatch", "RSTRING_LEN", "payload->other"},
      {"address_call_write", "RSTRING_LEN", "v"},
      {"pointer_call_write", "RSTRING_LEN", "v"},
    ])
    report.files.first.cutoffs.should be_empty
    functions = report.files.first.functions
    functions.find!(&.name.==("literal_call_keeps_guard")).findings.should be_empty
  end

  it "keeps compatible facts for one variable across guards and joins" do
    report = cruby_audit("multi_facts.c")
    findings = report.findings.map { |finding| {finding.function, finding.operation, finding.variable} }
    findings.should eq([
      {"keeps_negative_fact_across_join", "RSTRING_LEN", "v"},
      {"conjunction_false_edge", "RSTRING_LEN", "v"},
    ])
    functions = report.files.first.functions
    coexisting = functions.find!(&.name.==("coexisting_facts")).accesses.first.facts
    coexisting.map { |fact| {fact.variable, fact.type, fact.positive?} }.should eq([
      {"v", "array", false},
      {"v", "string", true},
    ])
    joined = functions.find!(&.name.==("keeps_negative_fact_across_join")).accesses
    joined.last.facts.map { |fact| {fact.variable, fact.type, fact.positive?} }.should eq([
      {"v", "array", false},
    ])
  end

  it "recognises simple helper guards and reports cutoffs for unmodelled guards" do
    report = cruby_audit("helper_guards.c")
    findings = report.findings.map { |finding| {finding.function, finding.operation, finding.variable} }
    findings.should eq([
      {"helper_unrecognized_guard", "RSTRING_LEN", "v"},
      {"unmodelled_or_guard", "RSTRING_LEN", "v"},
    ])
    functions = report.files.first.functions
    functions.find!(&.name.==("helper_statement_guard")).findings.should be_empty
    functions.find!(&.name.==("helper_predicate_guard")).findings.should be_empty
    cutoffs = report.files.first.cutoffs
    cutoffs.map(&.symbol).should eq(["helper_unrecognized_guard", "unmodelled_or_guard"])
    cutoffs[0].message.should contain("call to helper maybe_string")
    cutoffs[1].message.should contain("condition contains a guard form")
  end

  it "matches helper guard summaries to arguments at any parameter position" do
    report = cruby_audit("helper_guards_multi.c")
    findings = report.findings.map { |finding| {finding.function, finding.operation, finding.variable} }
    findings.should eq([
      {"helper_wrong_argument", "RSTRING_LEN", "v"},
      {"helper_second_param_unmodelled", "RSTRING_LEN", "v"},
    ])
    functions = report.files.first.functions
    ["helper_second_param_statement", "helper_second_param_predicate", "helper_two_params", "helper_forwarded_guards"].each do |name|
      functions.find!(&.name.==(name)).findings.should be_empty
    end
    cutoffs = report.files.first.cutoffs
    cutoffs.map(&.symbol).should eq(["helper_second_param_unmodelled"])
    cutoffs.first.message.should contain("call to helper maybe_string_after")
  end

  it "keeps dynamic array indices distinct and records the fallback reason" do
    report = cruby_audit("dynamic_indices.c")
    findings = report.findings.map { |finding| {finding.function, finding.operation, finding.variable} }
    findings.should eq([
      {"dynamic_index_other", "RSTRING_LEN", "values[j]"},
      {"dynamic_index_reassigned", "RSTRING_LEN", "values[i]"},
      {"complex_index_fallback", "RSTRING_LEN", "values"},
    ])
    functions = report.files.first.functions
    ["dynamic_index_guard", "constant_index_guard", "dynamic_index_helper_guard"].each do |name|
      functions.find!(&.name.==(name)).findings.should be_empty
    end
    guarded = functions.find!(&.name.==("dynamic_index_guard"))
    guarded.accesses.first.facts.map { |fact| {fact.variable, fact.type, fact.positive?} }.should eq([
      {"values[i]", "string", true},
    ])
    cutoffs = report.files.first.cutoffs
    cutoffs.map(&.symbol).should eq(["complex_index_fallback"])
    cutoffs.first.message.should contain("array index on values is not a known local variable or constant")
  end

  it "carries positive and negative path facts and intersects facts at a goto join" do
    report = cruby_audit("branch_guard.c")
    report.findings.map { |finding| {finding.function, finding.operation} }.should eq([
      {"one_branch_guard", "RSTRING_LEN"},
      {"label_guard_join", "RSTRING_LEN"},
    ])
    report.files.first.cutoffs.should be_empty

    functions = report.files.first.functions
    label = functions.find!(&.name.==("label_guard_join"))
    label.accesses.first.facts.should be_empty
    one_branch = functions.find!(&.name.==("one_branch_guard"))
    facts = one_branch.accesses.map { |access| {access.operation, access.facts.map { |fact| {fact.variable, fact.type, fact.positive?} }} }
    facts.should eq([
      {"RARRAY_LEN", [{"ary", "array", true}]},
      {"RSTRING_LEN", [{"ary", "array", false}]},
    ])

    early = functions.find!(&.name.==("early_return_negation"))
    early.findings.should be_empty
    early_facts = early.accesses.first.facts.map { |fact| {fact.variable, fact.type, fact.positive?} }
    early_facts.should eq([{"str", "string", true}])

    raised = functions.find!(&.name.==("raise_negation"))
    raised.findings.should be_empty
    raised_facts = raised.accesses.first.facts.map { |fact| {fact.variable, fact.type, fact.positive?} }
    raised_facts.should eq([{"ary", "array", true}])
  end

  it "exposes path facts in c-audit json" do
    output = IO::Memory.new
    error = IO::Memory.new
    args = ["c-audit", "--include", File.dirname(cruby_fixture("branch_guard.c")), "--format", "json", cruby_fixture("branch_guard.c")]
    code = Tartan::CLI.run(args, output, error)
    code.should eq(1)
    functions = JSON.parse(output.to_s)["functions"].as_a
    one_branch = functions.find! { |entry| entry["name"].as_s == "one_branch_guard" }
    access = one_branch["accesses"].as_a.find! { |entry| entry["operation"].as_s == "RSTRING_LEN" }
    fact = access["facts"].as_a.first
    fact["variable"].as_s.should eq("ary")
    fact["type"].as_s.should eq("array")
    fact["positive"].as_bool.should be_false
  end

  it "keeps a StringValue wrapper clean and reports its callers and inline factories" do
    report = cruby_audit("wrapper_returns.c")
    findings = report.findings.map { |finding| {finding.function, finding.operation, finding.variable} }
    findings.should eq([
      {"wrapper_result_access", "RSTRING_LEN", "converted"},
      {"inline_factory_access", "RSTRING_LEN", "rb_str_new_cstr"},
      {"inline_factory_access", "RSTRING_LEN", "rb_sym2str"},
    ])
    report.files.first.functions.find!(&.name.==("string_wrapper")).findings.should be_empty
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
