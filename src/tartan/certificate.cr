require "digest/sha256"
require "./ir"
require "./contracts"
require "./diagnostics"
require "./backends/lean4/emitter"
require "./certificate/tcb"
require "./certificate/manifest"
require "./certificate/bundle"
require "./certificate/checker"

module Tartan
  # Certificate bundles: what a third party checks instead of trusting TARTAN.
  # The bundle holds the canonical IR, the emitted module and a manifest that
  # names the toolchain, the contract set, the premises and the axioms, under
  # one id derived from semantic inputs only (ADR 0001).
  module Certificate
    extend self

    # The certificate hashes the IR with source positions and the derived
    # method id removed, so moving a method does not change its identity
    # (ADR 0001). The bundle still stores the full canonical IR, positions
    # included.
    def self.positionless(json : String) : String
      String.build do |io|
        JSON.build(io) { |builder| write_positionless(builder, JSON.parse(json)) }
      end
    end

    def self.ir_sha256(ir_json : String) : String
      Digest::SHA256.hexdigest(positionless(ir_json))
    end

    private def self.write_positionless(json : JSON::Builder, value : JSON::Any) : Nil
      if hash = value.as_h?
        json.object do
          hash.each do |name, item|
            next if name == "span" || name == "id"
            json.field(name) { write_positionless(json, item) }
          end
        end
      elsif array = value.as_a?
        json.array { array.each { |item| write_positionless(json, item) } }
      else
        json.raw value.to_json
      end
    end

    # Lean answers either "does not depend on any axioms" or with a bracketed
    # list. Anything else means the probe did not run, which is recorded rather
    # than silently treated as axiom-free.
    def self.axioms(output : String) : Array(String)
      return [] of String if output.includes?("does not depend on any axioms")
      match = output.match(/depends on axioms: \[(.+)\]/)
      return ["unknown"] unless match
      names = match[1].split(',').map(&.strip)
      names.reject(&.empty?)
    end

    # Two different primitive types are disjoint in `Tartan.Subtype`: no rule
    # relates them, so a subtyping obligation between them is false rather than
    # merely unproved. Only this case is treated as a refutation; any other
    # pair the emitter cannot prove stays an execution limit.
    # The predicate lives on the type algebra so the verifier can use it
    # without depending on the certificate layer.
    def self.refutable?(inferred : IR::Type, declared : IR::Type) : Bool
      IR::Type.refutable?(inferred, declared)
    end

    # Verifies a method and returns the report together with the bundle that
    # backs it. A refuted obligation still produces a bundle: a counterexample
    # is evidence and stays reproducible.
    def self.certify(
      method : IR::Method,
      lake : String,
      root : String = ".",
      workspace : String = Diagnostics::Verifier.project_dir,
      lean : String? = nil,
      refute : Bool = false,
    ) : Tuple(Diagnostics::Report, Bundle)
      emitter = Backends::Lean4::Emitter.new
      lean ||= refute ? emitter.emit_refutation(method) : emitter.emit(method)
      probe = "\n#print axioms #{emitter.theorem_name(method)}\n"
      outcome = Diagnostics::Verifier.verify_detailed(method, lake, workspace, lean, probe)
      tcb = Tcb.current(root, language_of(method), lean_version(lake, workspace))
      # A refuted module never reaches the axiom probe, so it records no axioms
      # instead of the "unknown" marker.
      proofs = refute ? [] of String : axioms(outcome.result.combined)
      bundle = build(method, outcome.report, lean, proofs, tcb)
      {outcome.report, bundle}
    end

    # The language the payload came from.  A certificate records the contract
    # table of that language, and a payload does not say which language it was
    # translated from, so the file it came from is the only evidence: a `.rb`
    # source is Ruby, and a payload with no source falls back to the provider
    # its premises name, then to the default.
    def self.language_of(method : IR::Method) : String
      return "ruby" if method.span.try(&.file.ends_with?(".rb"))
      provider = method.hypotheses.first?.try(&.provider)
      provider || "crystal"
    end

    def self.build(
      method : IR::Method,
      report : Diagnostics::Report,
      lean : String,
      axioms : Array(String),
      tcb : Tcb,
    ) : Bundle
      ir_json = IR::Serializer.dump_method(method)
      emitter = Backends::Lean4::Emitter.new
      subject = Subject.new("crystal", method.name, method.span)
      proof = Proof.new(emitter.theorem_name(method), emitter.statement(method), Digest::SHA256.hexdigest(lean), axioms)
      manifest = Manifest.new(
        Manifest::JUDGMENTS.first, report.verdict.to_token, subject, tcb,
        ir_sha256(ir_json), ir_json, method.hypotheses, proof,
      )
      Bundle.new(manifest, ir_json, lean)
    end

    # `lake env lean --version` prints the toolchain and its commit, which the
    # manifest pins so a reader knows exactly which checker ran.
    def self.lean_version(lake : String, workspace : String) : String?
      output = IO::Memory.new
      status = Process.run(lake, ["env", "lean", "--version"], output: output, error: Process::Redirect::Close, chdir: workspace)
      status.success? ? output.to_s : nil
    rescue IO::Error
      nil
    end
  end
end
