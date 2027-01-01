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
      # search extends the pool with the complement of each value for the
      # selected width.
      BOUNDARY   = [0_i64, 1_i64, -1_i64, 2_i64, -2_i64, 3_i64, -3_i64, Int64::MAX, Int64::MAX - 1, Int64::MIN, Int64::MIN + 1]
      BOUNDARY32 = [0_i64, 1_i64, -1_i64, 2_i64, -2_i64, 3_i64, -3_i64, Int32::MAX.to_i64, Int32::MAX.to_i64 - 1, Int32::MIN.to_i64, Int32::MIN.to_i64 + 1]

      # Emits and checks every clamp in the given C files.  A parse error is
      # raised to the caller so the CLI can report it as a toolchain error.
      def check(
        paths : Array(String),
        includes : Array(String) = [] of String,
        lake : String? = nil,
        workspace : String = Verifier.project_dir,
        width : Backends::Lean4::CrubyEmitter::Width = Backends::Lean4::CrubyEmitter::Width::W64,
      ) : Array(Result)
        results = [] of Result
        paths.each do |path|
          file = Frontends::CrubyC::Parser.parse(path, includes)
          file.functions.each do |function|
            function.clamps.each do |clamp|
              results << check_clamp(clamp, lake, workspace, width)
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
        width : Backends::Lean4::CrubyEmitter::Width,
      ) : Result
        result = result_for(clamp)
        unless lake
          return result.with(Verdict::Cutoff, reason: "lake is not on PATH")
        end
        key = obligation_key(clamp, workspace, lake, width)
        if record = Cache.fetch_obligation(key)
          return result_from(result, record, cached: true)
        end
        resolve(clamp, result, key, lake, workspace, width)
      end

      private def resolve(
        clamp : Frontends::CrubyC::Clamp,
        result : Result,
        key : String,
        lake : String,
        workspace : String,
        width : Backends::Lean4::CrubyEmitter::Width,
      ) : Result
        return store(key, result.with(Verdict::Proven), workspace) if compiles?(Backends::Lean4::CrubyEmitter.emit(clamp, width), lake, workspace)
        if witness = witness_for(clamp, width)
          if compiles?(Backends::Lean4::CrubyEmitter.emit_witness(clamp, witness, width), lake, workspace)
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

      private def obligation_key(
        clamp : Frontends::CrubyC::Clamp,
        workspace : String,
        lake : String,
        width : Backends::Lean4::CrubyEmitter::Width,
      ) : String
        normal = "#{clamp.function}|#{clamp.shape}|#{clamp.orig}|#{clamp.pos}|#{clamp.len}|#{width}"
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
      # with wrapping arithmetic at the platform width.  The search tries the
      # boundary pool, then values built by inverting a pool member (`-x`,
      # `x - 1`, `x + 1`, `max - x`) so a failure at an internal point is still
      # found; a verdict of refuted still needs Lean to accept the witness
      # module.
      def witness_for(clamp : Frontends::CrubyC::Clamp, width : Backends::Lean4::CrubyEmitter::Width = Backends::Lean4::CrubyEmitter::Width::W64) : Backends::Lean4::CrubyEmitter::Witness?
        pool = search_pool(width)
        pool.each do |orig|
          pool.each do |pos|
            pool.each do |len|
              next unless clamp_value(clamp, orig, pos, len, width) > wrap_sub(orig, pos, width)
              return Backends::Lean4::CrubyEmitter::Witness.new(orig, pos, len)
            end
          end
        end
        nil
      end

      # The boundary pool for the width plus its complements, deduplicated in
      # a stable order.
      def search_pool(width : Backends::Lean4::CrubyEmitter::Width = Backends::Lean4::CrubyEmitter::Width::W64) : Array(Int64)
        boundary = width == Backends::Lean4::CrubyEmitter::Width::W32 ? BOUNDARY32 : BOUNDARY
        max = width == Backends::Lean4::CrubyEmitter::Width::W32 ? Int32::MAX.to_i64 : Int64::MAX
        pool = boundary.dup
        boundary.each do |value|
          [0_i64 &- value, value &- 1_i64, value &+ 1_i64, max &- value].each do |candidate|
            pool << candidate unless pool.includes?(candidate)
          end
        end
        pool
      end

      private def clamp_value(clamp : Frontends::CrubyC::Clamp, orig : Int64, pos : Int64, len : Int64, width : Backends::Lean4::CrubyEmitter::Width) : Int64
        if clamp.shape.additive?
          orig < wrap_add(pos, len, width) ? wrap_sub(orig, pos, width) : len
        else
          len > wrap_sub(orig, pos, width) ? wrap_sub(orig, pos, width) : len
        end
      end

      private def wrap_add(left : Int64, right : Int64, width : Backends::Lean4::CrubyEmitter::Width) : Int64
        return left &+ right if width == Backends::Lean4::CrubyEmitter::Width::W64

        (left.to_i32 &+ right.to_i32).to_i64
      end

      private def wrap_sub(left : Int64, right : Int64, width : Backends::Lean4::CrubyEmitter::Width) : Int64
        return left &- right if width == Backends::Lean4::CrubyEmitter::Width::W64

        (left.to_i32 &- right.to_i32).to_i64
      end
    end
  end
end
