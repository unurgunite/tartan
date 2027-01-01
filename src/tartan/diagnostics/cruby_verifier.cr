require "../frontends/cruby_c/clamp"
require "../frontends/cruby_c/bounds"
require "../frontends/cruby_c/parser"
require "../backends/lean4/cruby_emitter"
require "./lean_runner"
require "./report"
require "./verifier"
require "../cache"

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
        # A bounds refutation's witness: the index and the buffer length it
        # violates.
        getter bounds_witness : NamedTuple(index: Int64, length: Int64)?
        getter reason : String?
        # True when the verdict came from the proof cache instead of Lean.
        getter? cached : Bool

        def initialize(
          @file : String,
          @function : String,
          @shape : String,
          @verdict : Verdict,
          @span : IR::SourceSpan,
          @witness : Backends::Lean4::CrubyEmitter::Witness? = nil,
          @reason : String? = nil,
          @bounds_witness : NamedTuple(index: Int64, length: Int64)? = nil,
          @cached : Bool = false,
        )
        end

        def with(
          verdict : Verdict,
          witness : Backends::Lean4::CrubyEmitter::Witness? = nil,
          reason : String? = nil,
          bounds_witness : NamedTuple(index: Int64, length: Int64)? = nil,
          cached : Bool = false,
        ) : Result
          Result.new(@file, @function, @shape, verdict, @span, witness, reason, bounds_witness, cached)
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
            function.bounds.each do |access|
              results << check_bounds(access, lake, workspace)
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
        key = obligation_key(clamp, workspace, lake)
        if record = Cache.fetch_obligation(key)
          return result_from(result, record, cached: true)
        end
        verdict = resolve(clamp, result, key, lake, workspace)
        verdict
      end

      private def resolve(
        clamp : Frontends::CrubyC::Clamp,
        result : Result,
        key : String,
        lake : String,
        workspace : String,
      ) : Result
        return store(key, result.with(Verdict::Proven), workspace) if compiles?(Backends::Lean4::CrubyEmitter.emit(clamp), lake, workspace)
        if witness = witness_for(clamp)
          if compiles?(Backends::Lean4::CrubyEmitter.emit_witness(clamp, witness), lake, workspace)
            return store(key, result.with(Verdict::Refuted, witness: witness), workspace)
          end
        end
        store(key, result.with(Verdict::Cutoff, reason: "the bound did not close and no counterexample was verified"), workspace)
      end

      private def store(key : String, result : Result, workspace : String) : Result
        return result unless Cache.enabled?
        record = Cache::ObligationRecord.new(result.verdict.to_token, result.witness.try { |item| {orig: item.orig, pos: item.pos, len: item.len} }, result.reason)
        Cache.store_obligation(key, record, workspace)
        result
      end

      private def result_from(result : Result, record : Cache::ObligationRecord, cached : Bool) : Result
        witness = record.witness.try { |item| Backends::Lean4::CrubyEmitter::Witness.new(item[:orig], item[:pos], item[:len]) }
        result.with(Verdict.from_token(record.verdict), witness: witness, reason: record.reason, cached: cached)
      end

      private def obligation_key(clamp : Frontends::CrubyC::Clamp, workspace : String, lake : String) : String
        normal = "#{clamp.function}|#{clamp.shape}|#{clamp.orig}|#{clamp.pos}|#{clamp.len}"
        Cache.obligation_key(normal, workspace, lake)
      end

      private def check_bounds(
        access : Frontends::CrubyC::BoundsAccess,
        lake : String?,
        workspace : String,
      ) : Result
        result = Result.new(access.span.file, access.function, "bounds", Verdict::Cutoff, access.span)
        unless lake
          return result.with(Verdict::Cutoff, reason: "lake is not on PATH")
        end
        if access.guarded?
          return result.with(Verdict::Proven) if compiles?(Backends::Lean4::CrubyEmitter.emit_bounds(access), lake, workspace)
          return result.with(Verdict::Cutoff, reason: "the bound did not close")
        end
        # Unguarded: the index may be negative or at the length, so a witness
        # index that violates `0 <= i < len` is checked by Lean before it is
        # reported.  Index 0 with length 0 is the smallest such witness.
        witness = bounds_witness(access)
        if compiles?(Backends::Lean4::CrubyEmitter.emit_bounds_witness(access, witness[:index], witness[:length]), lake, workspace)
          return Result.new(access.span.file, access.function, "bounds", Verdict::Refuted, access.span, bounds_witness: witness)
        end
        result.with(Verdict::Cutoff, reason: "no counterexample was verified")
      end

      # The smallest index violating the bound: with length 0, index 0 is not
      # below the length.
      private def bounds_witness(access : Frontends::CrubyC::BoundsAccess) : NamedTuple(index: Int64, length: Int64)
        {index: 0_i64, length: 0_i64}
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
