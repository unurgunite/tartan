require "../frontends/cruby_c/clamp"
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
          @cached : Bool = false,
        )
        end

        def with(
          verdict : Verdict,
          witness : Backends::Lean4::CrubyEmitter::Witness? = nil,
          reason : String? = nil,
          cached : Bool = false,
        ) : Result
          Result.new(@file, @function, @shape, verdict, @span, witness, reason, cached)
        end
      end

      # Boundary pool the witness search draws from.  A wrapping sum only fails
      # near the ends of the range, so the extremes, their neighbours and the
      # constants a clamp commonly compares against cover the family; the
      # search extends the pool with the complement of each value below.
      BOUNDARY = [
        0_i64, 1_i64, -1_i64, 2_i64, -2_i64, 3_i64, -3_i64,
        Int64::MAX, Int64::MAX - 1, Int64::MIN, Int64::MIN + 1,
      ]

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
            function.unrecognised_clamps.each do |clamp|
              results << Result.new(clamp.span.file, clamp.function, "unrecognised", Verdict::Cutoff, clamp.span, reason: clamp.reason)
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
      # with wrapping 64-bit arithmetic.  The search tries the boundary pool,
      # then values built by inverting a pool member (`-x`, `x - 1`, `x + 1`,
      # `max - x`) so a failure at an internal point is still found; a verdict
      # of refuted still needs Lean to accept the witness module.
      def witness_for(clamp : Frontends::CrubyC::Clamp) : Backends::Lean4::CrubyEmitter::Witness?
        pool = search_pool
        pool.each do |orig|
          pool.each do |pos|
            pool.each do |len|
              next unless clamp_value(clamp, orig, pos, len) > orig &- pos
              return Backends::Lean4::CrubyEmitter::Witness.new(orig, pos, len)
            end
          end
        end
        nil
      end

      # The boundary pool plus its complements, deduplicated in a stable order.
      def search_pool : Array(Int64)
        pool = BOUNDARY.dup
        BOUNDARY.each do |value|
          [0_i64 &- value, value &- 1_i64, value &+ 1_i64, Int64::MAX &- value].each do |candidate|
            pool << candidate unless pool.includes?(candidate)
          end
        end
        pool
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
