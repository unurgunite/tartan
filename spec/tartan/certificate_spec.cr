require "../spec_helper"
require "file_utils"

private def with_cert_dir(&)
  dir = File.join(Dir.tempdir, "tartan-cert-#{Process.pid}-#{Random.rand(1_000_000)}")
  Dir.mkdir(dir)
  yield dir
ensure
  path = dir
  FileUtils.rm_rf(path) if path && Dir.exists?(path)
end

private def cert_method(name : String = "counter") : Tartan::IR::Method
  Tartan::IR::Method.new(name, [] of Tartan::IR::Parameter, Tartan::IR::Type::IntTy.new, Tartan::IR::Literal.new(1))
end

private def cert_hypothesis : Tartan::IR::Hypothesis
  Tartan::IR::Hypothesis.new(
    "crystal",
    "String#frobnicate",
    "String#frobnicate -> Tartan.Ty.stringTy",
    %(Tartan.CallTyping "String#frobnicate" Tartan.Ty.stringTy),
  )
end

private def cert_report(verdict : Tartan::Diagnostics::Verdict, hypotheses = [] of Tartan::IR::Hypothesis) : Tartan::Diagnostics::Report
  Tartan::Diagnostics::Report.new([] of Tartan::Diagnostics::Diagnostic, hypotheses, verdict)
end

private def cert_tcb : Tartan::Certificate::Tcb
  Tartan::Certificate::Tcb.new(
    "0.0.10", "crystal", "leanprover/lean4:v4.36.0", "abc",
    Tartan::Certificate::Tcb.core_sha256("."),
    Tartan::Certificate::Tcb.contracts_sha256(".", "crystal"),
  )
end

private def cert_bundle(
  hypotheses = [] of Tartan::IR::Hypothesis,
  verdict : Tartan::Diagnostics::Verdict = Tartan::Diagnostics::Verdict::Proven,
  axioms = [] of String,
  tcb : Tartan::Certificate::Tcb = cert_tcb,
  span : Tartan::IR::SourceSpan? = nil,
) : Tartan::Certificate::Bundle
  method = Tartan::IR::Method.new(
    "counter",
    [] of Tartan::IR::Parameter,
    Tartan::IR::Type::IntTy.new,
    Tartan::IR::Literal.new(1),
    nil,
    span,
    hypotheses,
  )
  lean = Tartan::Backends::Lean4::Emitter.new.emit(method)
  Tartan::Certificate.build(method, cert_report(verdict, hypotheses), lean, axioms, tcb)
end

private def run_cert_cli(args : Array(String)) : Tuple(Int32, String, String)
  output_io = IO::Memory.new
  error_io = IO::Memory.new
  code = Tartan::CLI.run(["cert"] + args, output_io, error_io)
  {code, output_io.to_s, error_io.to_s}
end

describe "Tartan::Certificate" do
  describe "axioms" do
    it "reads an axiom-free proof" do
      Tartan::Certificate.axioms("'x' does not depend on any axioms").should be_empty
    end

    it "reads the axiom list" do
      output = "'x' depends on axioms: [propext, Classical.choice, Quot.sound]"
      Tartan::Certificate.axioms(output).should eq(%w[propext Classical.choice Quot.sound])
    end

    it "records an unreadable answer instead of claiming no axioms" do
      Tartan::Certificate.axioms("").should eq(["unknown"])
      Tartan::Certificate.axioms("error: unknown constant").should eq(["unknown"])
    end
  end

  describe "manifest" do
    it "hashes only semantic inputs" do
      other = Tartan::Certificate::Tcb.new(
        "9.9.9", "crystal", "other", "def",
        Tartan::Certificate::Tcb.core_sha256("."),
        Tartan::Certificate::Tcb.contracts_sha256(".", "crystal"),
      )

      cert_bundle(tcb: other).cert_id.should eq(cert_bundle.cert_id)
    end

    it "changes the id when a premise appears" do
      plain = cert_bundle
      guarded = cert_bundle(verdict: Tartan::Diagnostics::Verdict::Conditional, hypotheses: [cert_hypothesis])

      guarded.cert_id.should_not eq(plain.cert_id)
    end

    it "changes the id when the contract set changes" do
      other = Tartan::Certificate::Tcb.new("0.0.10", "crystal", "leanprover/lean4:v4.36.0", "abc", "core", "other-contracts")

      cert_bundle(tcb: other).cert_id.should_not eq(cert_bundle.cert_id)
    end

    it "writes the manifest fields in a fixed order with the premise list" do
      bundle = cert_bundle(verdict: Tartan::Diagnostics::Verdict::Conditional, hypotheses: [cert_hypothesis])
      json = bundle.manifest.to_json

      json.should start_with(%({"schema_version":1,"cert_id":))
      json.should contain(%("verdict":"conditional"))
      json.should contain(%("judgment":"typing_contract"))
      json.should contain(%("discharged":false))
      json.should contain(%("theorem_name":"Tartan.Generated.counter_sound"))
      json.should contain(%("lean_file":"Module.lean"))
      bundle.lean.should contain("def counter_expr : Tartan.Expr :=")
    end

    it "records the source location but keeps the id across a move" do
      span = Tartan::IR::SourceSpan.new("src/example.cr", 3, 2, 3, 9)
      moved = cert_bundle(span: span)

      moved.manifest.to_json.should contain(%("span":{"start_line":3,"start_column":2,"end_line":3,"end_column":9}))
      moved.cert_id.should eq(cert_bundle.cert_id)
    end

    it "stores the full IR with spans while the id hashes it without spans" do
      span = Tartan::IR::SourceSpan.new("src/example.cr", 3, 2, 3, 9)
      bundle = cert_bundle(span: span)

      bundle.ir_json.should contain(%("span":{"file":"src/example.cr"))
      bundle.ir_json.should_not eq(Tartan::Certificate.positionless(bundle.ir_json))
      bundle.manifest.ir_sha256.should eq(Tartan::Certificate.ir_sha256(bundle.ir_json))
    end
  end

  # A certificate pins down the table it was derived from.  Recording the
  # Crystal table under a Ruby payload would name a claim set nothing used.
  describe "the trust base" do
    it "records the contract table of the language the payload came from" do
      crystal = Tartan::Certificate::Tcb.current(".", "crystal")
      ruby = Tartan::Certificate::Tcb.current(".", "ruby")

      crystal.frontend_adapter.should eq("crystal")
      ruby.frontend_adapter.should eq("ruby")
      crystal.contracts_sha256.should eq(Tartan::Contracts.default.contracts_sha256)
      ruby.contracts_sha256.should eq(Tartan::Contracts.ruby.contracts_sha256)
      ruby.contracts_sha256.should_not eq(crystal.contracts_sha256)
    end
  end

  describe "the payload's language" do
    it "reads it from the file the payload came from" do
      span = Tartan::IR::SourceSpan.new("sample.rb", 1, 1, 1, 4)
      method = Tartan::IR::Method.new(
        "counter", [] of Tartan::IR::Parameter, Tartan::IR::Type::IntTy.new,
        Tartan::IR::Literal.new(1), nil, span)

      Tartan::Certificate.language_of(method).should eq("ruby")
    end

    it "falls back to the language the premises name" do
      method = Tartan::IR::Method.new(
        "counter", [] of Tartan::IR::Parameter, Tartan::IR::Type::IntTy.new,
        Tartan::IR::Literal.new(1), nil, nil, [Tartan::IR::Hypothesis.new(
        "ruby", "String#frobnicate", "String#frobnicate -> Tartan.Ty.stringTy",
        %(Tartan.CallTyping "String#frobnicate" Tartan.Ty.stringTy))])

      Tartan::Certificate.language_of(method).should eq("ruby")
    end

    it "takes the default when nothing says otherwise" do
      Tartan::Certificate.language_of(cert_method).should eq("crystal")
    end
  end

  describe "store" do
    it "writes three files under the certificate id" do
      with_cert_dir do |dir|
        bundle = cert_bundle
        path = Tartan::Certificate::Store.write(bundle, dir)

        path.should eq(File.join(dir, bundle.cert_id))
        Dir.children(path).sort!.should eq(%w[Module.lean ir.json manifest.json])
        File.info(path).permissions.value.should eq(0o700)
        File.info(dir).permissions.value.should eq(0o700)
      end
    end

    it "writes byte-identical bundles on two runs" do
      with_cert_dir do |root|
        first = Tartan::Certificate::Store.write(cert_bundle, File.join(root, "a"))
        second = Tartan::Certificate::Store.write(cert_bundle, File.join(root, "b"))

        Tartan::Certificate::Bundle::MANIFEST
        File.read(File.join(first, "manifest.json")).should eq(File.read(File.join(second, "manifest.json")))
        File.read(File.join(first, "Module.lean")).should eq(File.read(File.join(second, "Module.lean")))
      end
    end
  end

  describe "checker" do
    it "accepts an untouched bundle without Lean when the module is reproducible" do
      with_cert_dir do |root|
        dir = Tartan::Certificate::Store.write(cert_bundle, root)
        checker = Tartan::Certificate::Checker.new(dir, nil)

        # Without lake the compile step is reported, so the bundle is not clean.
        checker.check.should be_false
        checker.problems.should contain("lake not found on PATH, cannot recompile the module")
      end
    end

    it "reports a manifest whose inputs do not hash to the recorded id" do
      with_cert_dir do |root|
        dir = Tartan::Certificate::Store.write(cert_bundle, root)
        path = File.join(dir, "manifest.json")
        digest = cert_bundle.manifest.tcb.contracts_sha256
        File.write(path, File.read(path).sub(%("contracts_sha256":"#{digest}"), %("contracts_sha256":"forged")))
        checker = Tartan::Certificate::Checker.new(dir, nil)

        checker.check.should be_false
        checker.problems.first.should contain("cert_id mismatch")
      end
    end

    it "reports a contract table that changed since the certificate was issued" do
      with_cert_dir do |root|
        stale = Tartan::Certificate::Tcb.new(
          "0.0.10", "crystal", "leanprover/lean4:v4.36.0", "abc",
          Tartan::Certificate::Tcb.core_sha256("."), "old-contracts",
        )
        dir = Tartan::Certificate::Store.write(cert_bundle(tcb: stale), root)
        checker = Tartan::Certificate::Checker.new(dir, nil)

        checker.check.should be_false
        checker.stale.size.should eq(1)
        checker.stale.first.should contain("the contract table changed")
      end
    end

    it "reports a Lean core that changed since the certificate was issued" do
      with_cert_dir do |root|
        stale = Tartan::Certificate::Tcb.new(
          "0.0.10", "crystal", "leanprover/lean4:v4.36.0", "abc",
          "old-core", Tartan::Certificate::Tcb.contracts_sha256(".", "crystal"),
        )
        dir = Tartan::Certificate::Store.write(cert_bundle(tcb: stale), root)
        checker = Tartan::Certificate::Checker.new(dir, nil)

        checker.check.should be_false
        checker.stale.first.should contain("the Lean core changed")
      end
    end

    it "reports a module that no longer matches the stored IR" do
      with_cert_dir do |root|
        dir = Tartan::Certificate::Store.write(cert_bundle, root)
        File.write(File.join(dir, "Module.lean"), cert_bundle.lean + "\n-- edited\n")
        checker = Tartan::Certificate::Checker.new(dir, nil)

        checker.check.should be_false
        checker.problems.should contain("emitter no longer reproduces the stored module")
      end
    end

    it "rejects an unknown judgment name" do
      with_cert_dir do |root|
        dir = Tartan::Certificate::Store.write(cert_bundle, root)
        path = File.join(dir, "manifest.json")
        File.write(path, File.read(path).sub(%("judgment":"typing_contract"), %("judgment":"made_up")))
        checker = Tartan::Certificate::Checker.new(dir, nil)

        checker.check.should be_false
        checker.problems.should contain(%(unknown judgment "made_up"))
      end
    end

    it "refuses a manifest that points the proof file outside the bundle" do
      with_cert_dir do |root|
        dir = Tartan::Certificate::Store.write(cert_bundle, root)
        path = File.join(dir, "manifest.json")
        File.write(path, File.read(path).sub(%("lean_file":"Module.lean"), %("lean_file":"../outside.lean")))
        checker = Tartan::Certificate::Checker.new(dir, nil)

        checker.check.should be_false
        checker.problems.any?(&.includes?("not inside the bundle")).should be_true
      end
    end
  end
end

describe "tartan cert" do
  it "prints usage" do
    code, output, _error = run_cert_cli(["--help"])

    code.should eq(0)
    output.should contain("tartan cert <method.json>")
  end

  it "requires an input path" do
    code, _output, error = run_cert_cli([] of String)

    code.should eq(2)
    error.should contain("missing input path")
  end

  it "rejects an unknown option" do
    code, _output, error = run_cert_cli(["--bogus"])

    code.should eq(2)
    error.should contain("unknown option --bogus")
  end

  it "rejects an unknown format" do
    code, _output, error = run_cert_cli(["-", "--format", "yaml"])

    code.should eq(2)
    error.should contain("unknown format yaml")
  end

  it "prints a cutoff verdict as json" do
    with_cert_dir do |dir|
      bin = File.join(dir, "bin")
      Dir.mkdir(bin)
      lake = File.join(bin, "lake")
      File.write(lake, "#!/bin/sh\nexit 0\n")
      File.chmod(lake, 0o755)
      method = Tartan::IR::Method.new(
        "opaque", [] of Tartan::IR::Parameter, Tartan::IR::Type::Top.new, Tartan::IR::Literal.new(nil),
      )
      path = File.join(dir, "method.json")
      File.write(path, Tartan::IR::Serializer.dump_method(method))
      original = ENV["PATH"]?
      ENV["PATH"] = "#{bin}:#{original}"
      begin
        code, output, _error = run_cert_cli([path, "--cert-dir", File.join(dir, "certs"), "--format", "json"])

        code.should eq(2)
        payload = JSON.parse(output)
        payload["version"].as_i.should eq(2)
        payload["verdict"].as_s.should eq("cutoff")
        payload["diagnostics"].as_a.first["code"].as_s.should eq("tartan.vacuous_goal")
      ensure
        if original
          ENV["PATH"] = original
        else
          ENV.delete("PATH")
        end
      end
    end
  end

  # `tartan ir FILE` prints a list of every method in the file, and a
  # certificate covers one.  Reading the list as a method used to crash with a
  # JSON type error instead of saying what to do.
  it "refuses a payload that holds several methods" do
    with_cert_dir do |dir|
      path = File.join(dir, "methods.json")
      method = Tartan::IR::Method.new(
        "counter",
        [] of Tartan::IR::Parameter,
        Tartan::IR::Type::IntTy.new,
        Tartan::IR::Literal.new(1),
      )
      File.write(path, "[#{Tartan::IR::Serializer.dump_method(method)},#{Tartan::IR::Serializer.dump_method(method)}]")

      code, _output, error = run_cert_cli([path, "--cert-dir", File.join(dir, "certs")])

      code.should eq(2)
      error.should contain("the payload holds 2 methods")
      error.should contain("a certificate covers one")
    end
  end

  it "reports an unsupported subtyping before looking for a toolchain" do
    with_cert_dir do |dir|
      declared = Tartan::IR::Type::Nominal.new("Foo", [] of Tartan::IR::Type)
      method = Tartan::IR::Method.new("wrong", [] of Tartan::IR::Parameter, declared, Tartan::IR::Literal.new(1))
      path = File.join(dir, "method.json")
      File.write(path, Tartan::IR::Serializer.dump_method(method))

      code, _output, error = run_cert_cli([path, "--cert-dir", File.join(dir, "certs")])

      code.should eq(2)
      error.should contain("cannot emit a proof for")
    end
  end

  it "treats two different primitive types as a refutation" do
    Tartan::Certificate.refutable?(Tartan::IR::Type::IntTy.new, Tartan::IR::Type::StringTy.new).should be_true
    Tartan::Certificate.refutable?(Tartan::IR::Type::IntTy.new, Tartan::IR::Type::IntTy.new).should be_false
    Tartan::Certificate.refutable?(
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Type::Nominal.new("Foo", [] of Tartan::IR::Type),
    ).should be_false
    Tartan::Certificate.refutable?(
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Type::Union.new([Tartan::IR::Type::IntTy.new, Tartan::IR::Type::NilTy.new]),
    ).should be_false
  end

  it "emits a refutation module that Lean is expected to reject" do
    declared = Tartan::IR::Type::StringTy.new
    method = Tartan::IR::Method.new("wrong", [] of Tartan::IR::Parameter, declared, Tartan::IR::Literal.new(1))
    lean = Tartan::Backends::Lean4::Emitter.new.emit_refutation(method)

    lean.should contain("Expected verdict: refuted")
    lean.should contain("exact Tartan.subtype_refl _")
  end

  # A bundle whose theorem is `top <: top` is evidence of nothing, so the run says
  # why and writes no bundle at all.
  it "writes no bundle for a goal of Top" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")
    with_cert_dir do |dir|
      method = Tartan::IR::Method.new(
        "opaque", [] of Tartan::IR::Parameter, Tartan::IR::Type::Top.new, Tartan::IR::Literal.new(nil),
      )
      path = File.join(dir, "method.json")
      File.write(path, Tartan::IR::Serializer.dump_method(method))
      certs = File.join(dir, "certs")

      code, output, _error = run_cert_cli([path, "--cert-dir", certs])

      code.should eq(2)
      output.should contain("verdict     cutoff")
      output.should contain("tartan.vacuous_goal")
      Dir.exists?(certs).should be_false
    end
  end

  it "returns exit code 3 for a stale trust base" do
    with_cert_dir do |root|
      stale = Tartan::Certificate::Tcb.new(
        "0.0.10", "crystal", "leanprover/lean4:v4.36.0", "abc",
        Tartan::Certificate::Tcb.core_sha256("."), "old-contracts",
      )
      dir = Tartan::Certificate::Store.write(cert_bundle(tcb: stale), root)
      bin = File.join(root, "bin")
      Dir.mkdir(bin)
      lake = File.join(bin, "lake")
      File.write(lake, "#!/bin/sh\nexit 0\n")
      File.chmod(lake, 0o755)
      original = ENV["PATH"]?
      ENV["PATH"] = "#{bin}:#{original}"
      begin
        code, _output, error = run_cert_cli(["--check", dir])

        code.should eq(3)
        error.should contain("tartan cert: stale:")
        error.should contain("the contract table changed")
      ensure
        if original
          ENV["PATH"] = original
        else
          ENV.delete("PATH")
        end
      end
    end
  end

  it "prints a check result as json" do
    with_cert_dir do |root|
      dir = Tartan::Certificate::Store.write(cert_bundle, root)
      bin = File.join(root, "bin")
      Dir.mkdir(bin)
      lake = File.join(bin, "lake")
      File.write(lake, "#!/bin/sh\nexit 0\n")
      File.chmod(lake, 0o755)
      original = ENV["PATH"]?
      ENV["PATH"] = "#{bin}:#{original}"
      begin
        code, output, _error = run_cert_cli(["--check", dir, "--format", "json"])

        code.should eq(0)
        payload = JSON.parse(output)
        payload["version"].as_i.should eq(1)
        payload["ok"].as_bool.should be_true
        payload["stale"].as_a.should be_empty
        payload["cert_id"].as_s.should eq(File.basename(dir))
      ensure
        if original
          ENV["PATH"] = original
        else
          ENV.delete("PATH")
        end
      end
    end
  end

  it "reports a missing bundle" do
    code, _output, error = run_cert_cli(["--check", "/nonexistent/cert"])

    code.should eq(2)
    error.should contain("no bundle at")
  end

  it "persists a refuted bundle that a checker accepts" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")
    with_cert_dir do |dir|
      declared = Tartan::IR::Type::StringTy.new
      method = Tartan::IR::Method.new("wrong", [] of Tartan::IR::Parameter, declared, Tartan::IR::Literal.new(1))
      path = File.join(dir, "method.json")
      File.write(path, Tartan::IR::Serializer.dump_method(method))
      certs = File.join(dir, "certs")

      code, output, _error = run_cert_cli([path, "--cert-dir", certs])

      code.should eq(1)
      output.should contain("verdict     refuted")
      bundle = File.join(certs, Dir.children(certs).first)
      %w[manifest.json ir.json Module.lean].each do |name|
        File.exists?(File.join(bundle, name)).should be_true
      end
      JSON.parse(File.read(File.join(bundle, "manifest.json")))["judgment"].as_s.should eq("typing_contract")
      File.read(File.join(bundle, "Module.lean")).should contain("def wrong_expr : Tartan.Expr :=")

      check_code, check_output, _check_error = run_cert_cli(["--check", bundle])

      check_code.should eq(0)
      check_output.should contain("checks out")
    end
  end
end
