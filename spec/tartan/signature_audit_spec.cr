require "../spec_helper"

private def signature_audit_fixture(name : String) : String
  File.expand_path("../fixtures/signature_audit/#{name}", __DIR__)
end

private def signature_audit_declarations(name : String) : Tartan::Contracts::Declarations::Set
  Tartan::Contracts::Declarations.load(signature_audit_fixture(name))
end

private def with_fake_lake_exit(code : Int32, &)
  dir = File.join(Dir.tempdir, "tartan-signature-audit-#{Process.pid}-#{Random.rand(1_000_000)}")
  lake = File.join(dir, "lake")
  original = ENV["PATH"]?
  Dir.mkdir(dir)
  File.write(lake, "#!/bin/sh\nexit #{code}\n")
  File.chmod(lake, 0o755)
  ENV["PATH"] = "#{dir}:#{original}"
  yield
ensure
  if original
    ENV["PATH"] = original
  else
    ENV.delete("PATH")
  end
  if path = lake
    File.delete(path) if File.exists?(path)
  end
  if path = dir
    Dir.delete(path) if Dir.exists?(path)
  end
end

private def run_signature_audit_cli(args : Array(String)) : {Int32, String, String}
  output = IO::Memory.new
  error = IO::Memory.new
  code = Tartan::CLI.run(["signature-audit", *args], output, error)
  {code, output.to_s, error.to_s}
end

private def audit_method(body : Tartan::IR::Expr, declared : Tartan::IR::Type) : Tartan::IR::Method
  Tartan::IR::Method.new("sample", [] of Tartan::IR::Parameter, declared, body, nil, nil)
end

describe Tartan::SignatureAudit do
  it "picks a nil union and a primitive mismatch as candidates" do
    methods = Tartan::Frontends.translate_file(
      signature_audit_fixture("mismatch.rb"),
      signature_audit_declarations("mismatch.json"),
    ).methods
    pick = methods.find!(&.name.==("pick"))
    bad = methods.find!(&.name.==("bad"))
    Tartan::SignatureAudit.candidate_kind(pick).should eq(Tartan::SignatureAudit::Kind::NilUnion)
    Tartan::SignatureAudit.candidate_kind(bad).should eq(Tartan::SignatureAudit::Kind::Primitive)
  end

  it "ignores a matching declaration and a nil union the body never returns" do
    clean = Tartan::Frontends.translate_file(
      signature_audit_fixture("clean.rb"),
      signature_audit_declarations("clean.json"),
    ).methods.first
    Tartan::SignatureAudit.candidate_kind(clean).should be_nil

    # `node || "s"` infers nil | String, but no path of this body returns nil.
    nil_union = Tartan::IR::Type::Union.new([Tartan::IR::Type::NilTy.new, Tartan::IR::Type::StringTy.new])
    call = Tartan::IR::Call.new("helper", [] of Tartan::IR::Expr, nil_union)
    body = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::Truthy,
      Tartan::IR::Var.new("node", Tartan::IR::Type::StringTy.new),
      Tartan::IR::Literal.new("s"),
      call,
    )
    method = audit_method(body, Tartan::IR::Type::StringTy.new)
    Tartan::SignatureAudit.candidate_kind(method).should be_nil
    # The call result is a cutoff with a reason and a witness, never a finding.
    if skip = Tartan::SignatureAudit.nil_call_skip(method)
      skip.kind.should eq(Tartan::SignatureAudit::Kind::NilUnion)
      skip.reason.should contain("a call that may return nil (helper)")
      skip.reason.should contain("witness nil : Tartan.Ty.nilTy is not a Tartan.Ty.stringTy")
    else
      fail("expected a cutoff for a nilable call result")
    end
  end

  it "detects nil returns through call results and unknown calls" do
    methods = Tartan::Frontends.translate_file(
      signature_audit_fixture("nil_call.rb"),
      signature_audit_declarations("nil_call.json"),
    ).methods
    by_name = methods.to_h { |method| {method.name, method} }

    # A parameter whose type carries nil is returned directly: a finding.
    from_var = by_name["from_var"]
    Tartan::SignatureAudit.candidate_kind(from_var).should eq(Tartan::SignatureAudit::Kind::NilUnion)

    # A nilable call result is a cutoff with a reason, not a finding.
    from_call = by_name["from_call"]
    Tartan::SignatureAudit.candidate_kind(from_call).should be_nil
    if skip = Tartan::SignatureAudit.nil_call_skip(from_call)
      skip.kind.should eq(Tartan::SignatureAudit::Kind::NilUnion)
      skip.reason.should contain("a call that may return nil (maybe_value)")
      skip.reason.should contain("witness nil : Tartan.Ty.nilTy is not a Tartan.Ty.stringTy")
    else
      fail("expected a cutoff for a nilable call result")
    end

    # An unknown call next to an explicit nil is reported as a cutoff that
    # names the unknown call instead of claiming a finding.
    from_unknown = by_name["from_unknown"]
    Tartan::SignatureAudit.candidate_kind(from_unknown).should be_nil
    if skip = Tartan::SignatureAudit.nil_call_skip(from_unknown)
      skip.reason.should contain("the body returns nil on one path")
      skip.reason.should contain("a call with unknown return type (unknown_source)")
    else
      fail("expected a cutoff for an unknown call next to an explicit nil")
    end

    # `maybe_value(flag) || "ok"` never returns nil through the truthy arm.
    from_or = by_name["from_or"]
    Tartan::SignatureAudit.candidate_kind(from_or).should be_nil
    Tartan::SignatureAudit.nil_call_skip(from_or).should be_nil

    # A nil handed through a local assignment chain keeps its origin: a nil
    # literal is a finding, a nilable call is a cutoff naming the call.
    Tartan::SignatureAudit.candidate_kind(by_name["from_local_literal"]).should_not be_nil
    chain = by_name["from_local_chain"]
    Tartan::SignatureAudit.candidate_kind(chain).should be_nil
    if skip = Tartan::SignatureAudit.nil_call_skip(chain)
      skip.reason.should contain("a call that may return nil (maybe_value)")
    else
      fail("expected a cutoff for a nil carried through locals")
    end
    Tartan::SignatureAudit.candidate_kind(by_name["reassigned_clean"]).should be_nil
    Tartan::SignatureAudit.nil_call_skip(by_name["reassigned_clean"]).should be_nil
  end

  it "reports findings only when Lean rejects the obligation" do
    with_fake_lake_exit(1) do
      code, output, error = run_signature_audit_cli([
        signature_audit_fixture("mismatch.rb"),
        "--declarations", signature_audit_fixture("mismatch.json"),
      ])
      code.should eq(1)
      error.should be_empty
      output.should contain("Mismatch#pick: declared Tartan.Ty.stringTy")
      output.should contain("Mismatch#bad: declared Tartan.Ty.stringTy, body Tartan.Ty.nilTy, witness nil")
    end

    with_fake_lake_exit(0) do
      code, output, _error = run_signature_audit_cli([
        signature_audit_fixture("mismatch.rb"),
        "--declarations", signature_audit_fixture("mismatch.json"),
      ])
      code.should eq(0)
      output.should contain("skipped (nil_union) the obligation was accepted by Lean")
    end
  end

  it "writes nilable call results and unknown calls as cutoffs with a reason" do
    with_fake_lake_exit(1) do
      code, output, error = run_signature_audit_cli([
        signature_audit_fixture("nil_call.rb"),
        "--declarations", signature_audit_fixture("nil_call.json"),
      ])
      code.should eq(1)
      error.should be_empty
      output.should contain("NilCall#from_var: declared Tartan.Ty.stringTy, body Tartan.Ty.union")
      output.should contain("NilCall#explicit: declared Tartan.Ty.stringTy, body Tartan.Ty.nilTy")
      output.should contain("NilCall#from_call: skipped (nil_union) the body returns a call that may return nil (maybe_value)")
      output.should contain("NilCall#from_unknown: skipped (nil_union) the body returns nil on one path")
      output.should_not contain("NilCall#from_or:")
    end
  end

  it "writes findings as json" do
    with_fake_lake_exit(1) do
      code, output, _error = run_signature_audit_cli([
        signature_audit_fixture("mismatch.rb"),
        "--declarations", signature_audit_fixture("mismatch.json"),
        "--format", "json",
      ])
      code.should eq(1)
      payload = JSON.parse(output)
      payload["schema_version"].should eq(1)
      findings = payload["findings"].as_a
      findings.size.should eq(2)
      pick = findings.first
      pick["symbol"].should eq("Mismatch#pick")
      pick["kind"].should eq("nil_union")
      pick["witness"].as_s.should contain("nil")
      pick["file"].as_s.should end_with("mismatch.rb")
    end
  end

  it "accepts an RBS directory as declarations and exits 0 on a clean project" do
    with_fake_lake_exit(1) do
      code, output, error = run_signature_audit_cli([
        signature_audit_fixture("clean.rb"),
        "--declarations", signature_audit_fixture("sig"),
      ])
      code.should eq(0)
      error.should be_empty
      output.should be_empty
    end
  end

  it "rejects missing options and unknown formats" do
    code, _output, error = run_signature_audit_cli([signature_audit_fixture("clean.rb")])
    code.should eq(2)
    error.should contain("--declarations PATH or --gem NAME --gem-version VERSION is required")

    code, _output, error = run_signature_audit_cli([
      signature_audit_fixture("clean.rb"),
      "--declarations", signature_audit_fixture("clean.json"),
      "--format", "xml",
    ])
    code.should eq(2)
    error.should contain("unknown format xml")

    code, _output, error = run_signature_audit_cli([
      signature_audit_fixture("clean.rb"),
      "--declarations", signature_audit_fixture("clean.json"),
      "--gem", "demo",
    ])
    code.should eq(2)
    error.should contain("--gem and --gem-version must be supplied together")
  end
end
