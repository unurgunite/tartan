require "../frontends/cruby_c/clamp"
require "../frontends/cruby_c/parser"
require "../backends/lean4/cruby_emitter"
require "./lean_runner"
require "./report"
require "./verifier"

module Tartan
  module Diagnostics
    # Checks the length clamps recognised in CRuby C sources against the
    # `Tartan.CRuby` model.  An obligation carries no premise: it is proven when
    # the bound closes under Lean, and refuted only when Lean accepts the
    # negated bound at one concrete input.
    module CrubyVerifier
      extend self

      struct Result
        getter file : String
        getter function : String
        getter shape : String
        getter verdict : Verdict
        getter span : IR::SourceSpan
        getter witness : Backends::Lean4::CrubyEmitter::Witness?
        getter reason : String?

        def initialize(
          @file : String,
          @function : String,
          @shape : String,
          @verdict : Verdict,
          @span : IR::SourceSpan,
          @witness : Backends::Lean4::CrubyEmitter::Witness? = nil,
          @reason : String? = nil,
        )
        end

        def with(verdict : Verdict, witness : Backends::Lean4::CrubyEmitter::Witness? = nil, reason : String? = nil) : Result
          Result.new(@file, @function, @shape, verdict, @span, witness, reason)
        end
      end

      # Inputs the witness search evaluates.  The additive clamp wraps only near
      # the ends of the range, so both extremes and their neighbours are enough
      # for this family; the witness is confirmed by Lean before it is reported.
      SAMPLES = [0_i64, 1_i64, -1_i64, 2_i64, -2_i64, 3_i64, Int64::MAX, Int64::MIN, Int64::MAX - 1]

      # Emits and checks every clamp in the given C files.  A parse error is
      # raised to the caller so the CLI can report it as a toolchain error.
      def check(
        paths : Array(String),
        includes : Array(String) = [] of String,
        lake : String? = nil,
        workspace : String = Verifier.project_dir,
      ) : Array(Result)
        results = [] of Result
        paths.each do |path|
          file = Frontends::CrubyC::Parser.parse(path, includes)
          file.functions.each do |function|
            function.clamps.each do |clamp|
              results << check_clamp(clamp, lake, workspace)
            end
          end
        end
        results
      end

      private def check_clamp(
        clamp : Frontends::CrubyC::Clamp,
        lake : String?,
        workspace : String,
      ) : Result
        result = result_for(clamp)
        unless lake
          return result.with(Verdict::Cutoff, reason: "lake is not on PATH")
        end
        return result.with(Verdict::Proven) if compiles?(Backends::Lean4::CrubyEmitter.emit(clamp), lake, workspace)
        if witness = witness_for(clamp)
          if compiles?(Backends::Lean4::CrubyEmitter.emit_witness(clamp, witness), lake, workspace)
            return result.with(Verdict::Refuted, witness: witness)
          end
        end
        result.with(Verdict::Cutoff, reason: "the bound did not close and no counterexample was verified")
      end

      private def result_for(clamp : Frontends::CrubyC::Clamp) : Result
        Result.new(clamp.span.file, clamp.function, clamp.shape.to_s.downcase, Verdict::Cutoff, clamp.span)
      end

      private def compiles?(source : String, lake : String, workspace : String) : Bool
        File.tempfile("tartan-c-verify", ".lean") do |file|
          file.print source
          file.flush
          return LeanRunner.run(lake, file.path, workspace).success?
        end
        false
      end

      # Looks for an input the clamp bound fails at, evaluating the two shapes
      # with wrapping 64-bit arithmetic.  Values come from `SAMPLES` only; a
      # verdict of refuted still needs Lean to accept the witness module.
      private def witness_for(clamp : Frontends::CrubyC::Clamp) : Backends::Lean4::CrubyEmitter::Witness?
        SAMPLES.each do |orig|
          SAMPLES.each do |pos|
            SAMPLES.each do |len|
              next unless clamp_value(clamp, orig, pos, len) > orig &- pos
              return Backends::Lean4::CrubyEmitter::Witness.new(orig, pos, len)
            end
          end
        end
        nil
      end

      private def clamp_value(clamp : Frontends::CrubyC::Clamp, orig : Int64, pos : Int64, len : Int64) : Int64
        if clamp.shape.additive?
          orig < pos &+ len ? orig &- pos : len
        else
          len > orig &- pos ? orig &- pos : len
        end
      end
    end
  end
end
