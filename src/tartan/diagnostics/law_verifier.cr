require "../laws/law"
require "../backends/lean4/law_emitter"
require "./lean_runner"
require "./report"
require "./verifier"

module Tartan
  module Diagnostics
    # Checks laws from `.law` files with Lean.
    #
    # A law is proven when Lean accepts the emitted module.  When Lean rejects
    # it, the evaluator samples concrete types; a sampled violation becomes a
    # witness only after Lean accepts the negated instance at that assignment.
    # Everything else is a cutoff with the reason.
    module LawVerifier
      extend self

      struct Result
        getter file : String
        getter line : Int32
        getter name : String
        getter verdict : Verdict
        getter witness : Hash(String, String)?
        getter reason : String?

        def initialize(
          @file : String,
          @line : Int32,
          @name : String,
          @verdict : Verdict,
          @witness : Hash(String, String)? = nil,
          @reason : String? = nil,
        )
        end

        def with(verdict : Verdict, witness : Hash(String, String)? = nil, reason : String? = nil) : Result
          Result.new(@file, @line, @name, verdict, witness, reason)
        end
      end

      # Parses and checks every law in the given files.  A parse error is
      # raised to the caller so the CLI can report it as an error.
      def check(paths : Array(String), lake : String?, workspace : String = Verifier.project_dir) : Array(Result)
        results = [] of Result
        paths.each do |path|
          Laws::Parser.parse(File.read(path), path).each do |law|
            results << check_law(law, lake, workspace)
          end
        end
        results
      end

      private def check_law(law : Laws::Law, lake : String?, workspace : String) : Result
        result = Result.new(law.file, law.line, law.name, Verdict::Cutoff)
        unless lake
          return result.with(Verdict::Cutoff, reason: "lake is not on PATH")
        end
        return result.with(Verdict::Proven) if compiles?(Backends::Lean4::LawEmitter.emit(law), lake, workspace)
        result_for_failure(law, result, lake, workspace)
      end

      private def result_for_failure(law : Laws::Law, result : Result, lake : String, workspace : String) : Result
        witness = Laws::Evaluate.witness_for(law)
        unless witness
          reason = law.proof ? "Lean rejected the proof and no sampled type refuted the law" : "no proof script and no sampled type refuted the law"
          return result.with(Verdict::Cutoff, reason: reason)
        end
        unless compiles?(Backends::Lean4::LawEmitter.emit_witness(law, witness), lake, workspace)
          return result.with(Verdict::Cutoff, reason: "a sampled type violates the law but Lean did not accept the witness module")
        end
        rendered = {} of String => String
        witness.each { |param, value| rendered[param] = value.to_lean }
        result.with(Verdict::Refuted, witness: rendered)
      end

      private def compiles?(source : String, lake : String, workspace : String) : Bool
        File.tempfile("tartan-law", ".lean") do |file|
          file.print source
          file.flush
          return LeanRunner.run(lake, file.path, workspace).success?
        end
        false
      end
    end
  end
end
