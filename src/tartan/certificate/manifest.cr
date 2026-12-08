require "json"
require "digest/sha256"
require "../ir"
require "../diagnostics/report"
require "./tcb"

module Tartan
  module Certificate
    # The obligation a certificate is about. `span` is recorded but excluded
    # from the certificate id, so moving a method keeps its identity.
    struct Subject
      getter language : String
      getter symbol : String
      getter span : IR::SourceSpan?

      def initialize(@language : String, @symbol : String, @span : IR::SourceSpan? = nil)
      end
    end

    # What was proved about the subject.
    struct Proof
      getter theorem_name : String
      getter statement : String
      getter lean_sha256 : String
      getter axioms : Array(String)

      def initialize(
        @theorem_name : String,
        @statement : String,
        @lean_sha256 : String,
        @axioms : Array(String) = [] of String,
      )
      end
    end

    # The hashed subset of a manifest, in a fixed order.  Only semantic inputs
    # go in: a patch release, a renamed file or a moved method must not change
    # the identity of a certificate that is still true.
    def self.id_payload(
      schema_version : Int32,
      judgment : String,
      ir_sha256 : String,
      core_sha256 : String,
      contracts_sha256 : String,
      hypothesis_ids : Array(String),
    ) : String
      String.build do |io|
        JSON.build(io) do |json|
          json.object do
            json.field "schema_version", schema_version
            json.field "judgment", judgment
            json.field "ir_sha256", ir_sha256
            json.field "core_sha256", core_sha256
            json.field "contracts_sha256", contracts_sha256
            json.field "hypotheses" { json.array { hypothesis_ids.sort!.each { |id| json.string(id) } } }
          end
        end
      end
    end

    # The certificate manifest (ADR 0001): everything a third party needs to
    # identify, reproduce and re-check a result.
    #
    # `cert_id` hashes semantic inputs only. The TARTAN version, the file paths
    # and any timestamps are recorded but excluded, so a patch release, a
    # rename or a moved file does not invalidate a certificate that is still
    # true.
    class Manifest
      SCHEMA_VERSION = 1
      JUDGMENTS      = %w[typing_contract vm_assumption refinement]
      PROOF_FILE     = "Module.lean"

      getter schema_version : Int32
      getter judgment : String
      getter verdict : String
      getter subject : Subject
      getter tcb : Tcb
      getter ir_sha256 : String
      getter ir_payload : String
      getter hypotheses : Array(IR::Hypothesis)
      getter proof : Proof

      def initialize(
        @judgment : String,
        @verdict : String,
        @subject : Subject,
        @tcb : Tcb,
        @ir_sha256 : String,
        @ir_payload : String,
        @hypotheses : Array(IR::Hypothesis),
        @proof : Proof,
        @schema_version : Int32 = SCHEMA_VERSION,
      )
      end

      def axioms : Array(String)
        @proof.axioms
      end

      def cert_id : String
        Digest::SHA256.hexdigest(id_payload)
      end

      def id_payload : String
        Certificate.id_payload(
          @schema_version,
          @judgment,
          @ir_sha256,
          @tcb.core_sha256,
          @tcb.contracts_sha256,
          @hypotheses.map(&.id),
        )
      end

      def to_json : String
        String.build do |io|
          JSON.build(io) do |json|
            json.object do
              json.field "schema_version", @schema_version
              json.field "cert_id", cert_id
              json.field "judgment", @judgment
              json.field "verdict", @verdict
              write_subject(json)
              write_tcb(json)
              write_inputs(json)
              write_hypotheses(json)
              write_proof(json)
            end
          end
        end
      end

      private def write_subject(json : JSON::Builder) : Nil
        json.field "subject" do
          json.object do
            json.field "language", @subject.language
            json.field "symbol", @subject.symbol
            json.field "file", @subject.span.try(&.file)
            json.field "span" { write_span(json, @subject.span) }
          end
        end
      end

      private def write_span(json : JSON::Builder, span : IR::SourceSpan?) : Nil
        return json.null unless span
        json.object do
          json.field "start_line", span.start_line
          json.field "start_column", span.start_column
          json.field "end_line", span.end_line
          json.field "end_column", span.end_column
        end
      end

      private def write_tcb(json : JSON::Builder) : Nil
        json.field "tcb" do
          json.object do
            json.field "tartan_version", @tcb.tartan_version
            json.field "frontend_adapter", @tcb.frontend_adapter
            json.field "lean_toolchain", @tcb.lean_toolchain
            json.field "lean_commit", @tcb.lean_commit
            json.field "core_sha256", @tcb.core_sha256
            json.field "contracts_sha256", @tcb.contracts_sha256
          end
        end
      end

      private def write_inputs(json : JSON::Builder) : Nil
        json.field "inputs" do
          json.object do
            json.field "ir_sha256", @ir_sha256
            json.field "ir_payload" { json.raw @ir_payload }
          end
        end
      end

      private def write_hypotheses(json : JSON::Builder) : Nil
        json.field "hypotheses" do
          json.array do
            @hypotheses.each do |hypothesis|
              json.object do
                json.field "id", hypothesis.id
                json.field "provider", hypothesis.provider
                json.field "symbol", hypothesis.symbol
                json.field "contract", hypothesis.contract
                json.field "lean_prop", hypothesis.lean_prop
                json.field "discharged", false
                json.field "discharged_by_cert", nil
              end
            end
          end
        end
      end

      private def write_proof(json : JSON::Builder) : Nil
        json.field "proof" do
          json.object do
            json.field "theorem_name", @proof.theorem_name
            json.field "statement", @proof.statement
            json.field "lean_file", PROOF_FILE
            json.field "lean_sha256", @proof.lean_sha256
            json.field "axioms" do
              json.array { @proof.axioms.each { |axiom| json.string(axiom) } }
            end
          end
        end
      end
    end
  end
end
