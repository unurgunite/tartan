require "json"
require "digest/sha256"
require "../ir"
require "../diagnostics/verifier"
require "../backends/lean4/emitter"
require "./bundle"
require "./manifest"

module Tartan
  module Certificate
    # Re-checks a bundle without trusting the tool that produced it: the id is
    # recomputed from the stored inputs, the module is re-emitted from the
    # stored IR, and the result is compiled again (ADR 0001).
    class Checker
      getter dir : String
      getter problems : Array(String)
      # Places where the bundle is internally sound but the trust base on disk
      # is not the one it recorded.  Kept apart from `problems` so a caller can
      # tell an invalid bundle from a stale one.
      getter stale : Array(String)

      def initialize(@dir : String, @lake : String? = nil, @root : String = ".")
        @problems = [] of String
        @stale = [] of String
      end

      def check : Bool
        stored = read_manifest
        return false unless stored
        verify_judgment(stored)
        verify_id(stored)
        verify_digest(stored)
        verify_freshness(stored)
        method = verify_reproduction(stored)
        verify_compiles(stored) if method
        @problems.empty? && @stale.empty?
      end

      # A certificate records the trust base it was derived from.  Comparing it
      # with the files in the checkout says whether the proof still describes
      # the system on disk; it does not re-run the proof against the new core.
      private def verify_freshness(stored : StoredManifest) : Nil
        current_core = Tcb.core_sha256(@root)
        if current_core != stored.tcb.core_sha256
          @stale << "the Lean core changed since the certificate was issued: manifest records #{stored.tcb.core_sha256}, current files hash to #{current_core}"
        end
        current_contracts = Tcb.contracts_sha256(@root, stored.tcb.frontend_adapter)
        if current_contracts != stored.tcb.contracts_sha256
          @stale << "the contract table changed since the certificate was issued: manifest records #{stored.tcb.contracts_sha256}, current files hash to #{current_contracts}"
        end
      rescue ex : Error | Contracts::Error | IO::Error
        @problems << "cannot compare the recorded trust base with #{@root}: #{ex.message}"
      end

      private def read_manifest : StoredManifest?
        path = File.join(@dir, Bundle::MANIFEST)
        unless File.exists?(path)
          @problems << "missing #{Bundle::MANIFEST} in #{@dir}"
          return
        end
        begin
          StoredManifest.from_json(File.read(path))
        rescue ex : JSON::ParseException
          @problems << "cannot parse #{Bundle::MANIFEST}: #{ex.message}"
          nil
        end
      end

      # A manifest is untrusted input, so its judgment name must be one the
      # checker knows.  `typing_contract` is the current judgment for the pure
      # IR bridge; `refinement` is reserved for a later certificate mode.
      private def verify_judgment(stored : StoredManifest) : Nil
        return if Manifest::JUDGMENTS.includes?(stored.judgment)
        @problems << "unknown judgment #{stored.judgment.inspect}"
      end

      private def verify_id(stored : StoredManifest) : Nil
        verify_ir_digest(stored)

        payload = Certificate.id_payload(
          stored.schema_version,
          stored.judgment,
          stored.inputs.ir_sha256,
          stored.tcb.core_sha256,
          stored.tcb.contracts_sha256,
          stored.hypotheses.map(&.id),
        )
        computed = Digest::SHA256.hexdigest(payload)
        return if computed == stored.cert_id
        @problems << "cert_id mismatch: manifest says #{stored.cert_id}, inputs hash to #{computed}"
      end

      # The recorded IR digest must match the stored IR, otherwise the manifest
      # and the payload could describe different obligations.
      private def verify_ir_digest(stored : StoredManifest) : Nil
        digest = Certificate.ir_sha256(stored.inputs.ir_payload.to_json)
        return if digest == stored.inputs.ir_sha256
        @problems << "IR digest mismatch: manifest says #{stored.inputs.ir_sha256}, payload hashes to #{digest}"
      end

      # A manifest is untrusted input, so the file it names must stay inside the
      # bundle.  A name with a separator or a parent reference would otherwise
      # let a bundle read and compile any file on disk.
      private def bundle_path(name : String) : String?
        return if name.empty? || name == "." || name == ".."
        return unless name == File.basename(name)
        File.join(@dir, name)
      end

      private def verify_digest(stored : StoredManifest) : Nil
        path = bundle_path(stored.proof.lean_file)
        unless path
          @problems << "proof file #{stored.proof.lean_file.inspect} is not inside the bundle"
          return
        end
        unless File.exists?(path)
          @problems << "missing #{stored.proof.lean_file}"
          return
        end
        digest = Digest::SHA256.hexdigest(File.read(path))
        @problems << "Lean module digest mismatch: expected #{stored.proof.lean_sha256}, got #{digest}" unless digest == stored.proof.lean_sha256
      end

      # Re-emitting from the stored IR catches drift: a certificate whose
      # module no longer matches the emitter is stale, even if it compiles.
      private def verify_reproduction(stored : StoredManifest) : IR::Method?
        method = IR::Serializer.load_method(stored.inputs.ir_payload.to_json)
        emitted = emit_for(stored.verdict, method)
        path = bundle_path(stored.proof.lean_file)
        if path.nil? || !File.exists?(path)
          @problems << "cannot read the stored Lean module"
          return method
        end
        stored_lean = File.read(path)
        @problems << "emitter no longer reproduces the stored module" unless emitted == stored_lean
        statement = Backends::Lean4::Emitter.new.statement(method)
        @problems << "statement mismatch: manifest records #{stored.proof.statement}" unless statement == stored.proof.statement
        method
      rescue ex : ArgumentError | JSON::ParseException
        @problems << "cannot rebuild the IR from ir.json: #{ex.message}"
        nil
      end

      # A refuted bundle stores a module that is supposed to be rejected, so
      # reproduction has to use the same emitter mode that produced it.
      private def emit_for(verdict : String, method : IR::Method) : String
        emitter = Backends::Lean4::Emitter.new
        verdict == "refuted" ? emitter.emit_refutation(method) : emitter.emit(method)
      rescue ex : Backends::Lean4::Emitter::UnsupportedSubtyping
        @problems << "emitter cannot reproduce the stored module: #{ex.message}"
        ""
      end

      private def verify_compiles(stored : StoredManifest) : Nil
        lake = @lake
        unless lake
          @problems << "lake not found on PATH, cannot recompile the module"
          return
        end
        path = File.expand_path(File.join(@dir, Bundle::MODULE_FILE))
        result = Diagnostics::LeanRunner.run(lake, path, Diagnostics::Verifier.project_dir)
        # A refuted bundle is supposed to be rejected: the rejected module is
        # the counterexample, so a failure there is the expected outcome.
        unless result.success? || stored.verdict == "refuted"
          @problems << "Lean rejected the module: #{result.combined}"
        end
        verify_verdict(stored.verdict, result.success?)
      end

      # The verdict is metadata, so a recheck has to agree with it: a module
      # that compiles cannot back a refutation and vice versa.
      private def verify_verdict(verdict : String, accepted : Bool) : Nil
        if accepted && verdict == "refuted"
          @problems << "module compiles but the manifest records a refutation"
        elsif !accepted && (verdict == "proven" || verdict == "conditional")
          @problems << "manifest records #{verdict} but Lean rejected the module"
        end
      end
    end

    # The subset of a manifest a checker reads back.  Declared as plain structs
    # so the parser never needs an untyped JSON walk.
    private struct StoredInputs
      include JSON::Serializable

      getter ir_sha256 : String
      getter ir_payload : JSON::Any
    end

    private struct StoredTcb
      include JSON::Serializable

      getter frontend_adapter : String
      getter core_sha256 : String
      getter contracts_sha256 : String
    end

    private struct StoredHypothesis
      include JSON::Serializable

      getter id : String
    end

    private struct StoredProof
      include JSON::Serializable

      getter theorem_name : String
      getter statement : String
      getter lean_file : String
      getter lean_sha256 : String
      getter axioms : Array(String)
    end

    private struct StoredManifest
      include JSON::Serializable

      getter schema_version : Int32
      getter cert_id : String
      getter judgment : String
      getter verdict : String
      getter inputs : StoredInputs
      getter tcb : StoredTcb
      getter hypotheses : Array(StoredHypothesis)
      getter proof : StoredProof
    end
  end
end
