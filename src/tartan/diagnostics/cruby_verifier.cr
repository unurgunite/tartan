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
        paths.flat_map do |path|
          Frontends::CrubyC::Parser.parse(path, includes).functions.flat_map do |function|
            check_function(function, lake, workspace, width)
          end
        end
      end

      private def check_function(
        function : Frontends::CrubyC::LowFunction,
        lake : String?,
        workspace : String,
        width : Backends::Lean4::CrubyEmitter::Width,
      ) : Array(Result)
        results = function.clamps.map { |clamp| check_clamp(clamp, lake, workspace, width) }
        results.concat(function.unrecognised_clamps.map do |clamp|
          Result.new(clamp.span.file, clamp.function, "unrecognised", Verdict::Cutoff, clamp.span, reason: clamp.reason)
        end)
        results.concat(function.bounds.map { |access| check_bounds(access, lake, workspace) })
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
        type = width.type_name
        normal = "#{clamp.function}|#{clamp.shape}|#{clamp.orig}|#{clamp.pos}|#{clamp.len}|#{width}"
        unless clamp.preconditions.empty?
          normal += "|" + clamp.preconditions.map(&.to_lean(type)).join(";")
        end
        if clamp.condition_expr
          normal += "|" + clamp.lean_condition(type)
        end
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

      # Looks for an input the clamp bound fails at, evaluating the condition
      # with wrapping arithmetic at the platform width.  Values that violate a
      # path precondition are discarded.  The search tries the boundary pool,
      # then values built by inverting a pool member (`-x`, `x - 1`, `x + 1`,
      # `max - x`) so a failure at an internal point is still found; a verdict
      # of refuted still needs Lean to accept the witness module.
      def witness_for(clamp : Frontends::CrubyC::Clamp, width : Backends::Lean4::CrubyEmitter::Width = Backends::Lean4::CrubyEmitter::Width::W64) : Backends::Lean4::CrubyEmitter::Witness?
        pool = search_pool(width)
        values = {} of String => Int64
        pool.each do |orig|
          values[clamp.orig] = orig
          pool.each do |pos|
            values[clamp.pos] = pos
            pool.each do |len|
              values[clamp.len] = len
              next unless clamp.preconditions.all?(&.holds?(values))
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
          [wrap_sub(0_i64, value, width), wrap_sub(value, 1_i64, width), wrap_add(value, 1_i64, width), wrap_sub(max, value, width)].each do |candidate|
            pool << candidate unless pool.includes?(candidate)
          end
        end
        pool
      end

      private def clamp_value(clamp : Frontends::CrubyC::Clamp, orig : Int64, pos : Int64, len : Int64, width : Backends::Lean4::CrubyEmitter::Width) : Int64
        if condition_holds?(clamp, orig, pos, len, width)
          wrap_sub(orig, pos, width)
        else
          len
        end
      end

      private def condition_holds?(clamp : Frontends::CrubyC::Clamp, orig : Int64, pos : Int64, len : Int64, width : Backends::Lean4::CrubyEmitter::Width) : Bool
        if expr = clamp.condition_expr
          values = {clamp.orig => orig, clamp.pos => pos, clamp.len => len}
          eval_condition(expr, values, width)
        elsif clamp.shape.additive?
          orig < wrap_add(pos, len, width)
        else
          len > wrap_sub(orig, pos, width)
        end
      end

      private def eval_condition(expr : Frontends::CrubyC::ClampExpr?, values : Hash(String, Int64), width : Backends::Lean4::CrubyEmitter::Width) : Bool
        value = expr || return false
        case value.op
        when Frontends::CrubyC::ClampExpr::Op::And
          eval_condition(value.left, values, width) && eval_condition(value.right, values, width)
        when Frontends::CrubyC::ClampExpr::Op::Or
          eval_condition(value.left, values, width) || eval_condition(value.right, values, width)
        when Frontends::CrubyC::ClampExpr::Op::Not
          !eval_condition(value.left, values, width)
        else
          eval_comparison(value, values, width)
        end
      end

      private def eval_comparison(expr : Frontends::CrubyC::ClampExpr, values : Hash(String, Int64), width : Backends::Lean4::CrubyEmitter::Width) : Bool
        left = eval_int(expr.left, values, width)
        right = eval_int(expr.right, values, width)
        case expr.op
        when Frontends::CrubyC::ClampExpr::Op::Lt then left < right
        when Frontends::CrubyC::ClampExpr::Op::Le then left <= right
        when Frontends::CrubyC::ClampExpr::Op::Gt then left > right
        when Frontends::CrubyC::ClampExpr::Op::Ge then left >= right
        when Frontends::CrubyC::ClampExpr::Op::Eq then left == right
        when Frontends::CrubyC::ClampExpr::Op::Ne then left != right
        else                                           false
        end
      end

      private def eval_int(expr : Frontends::CrubyC::ClampExpr?, values : Hash(String, Int64), width : Backends::Lean4::CrubyEmitter::Width) : Int64
        value = expr || return 0_i64
        case value.op
        when Frontends::CrubyC::ClampExpr::Op::Var
          values[value.name]? || 0_i64
        when Frontends::CrubyC::ClampExpr::Op::Lit
          value.literal
        when Frontends::CrubyC::ClampExpr::Op::Add
          wrap_add(eval_int(value.left, values, width), eval_int(value.right, values, width), width)
        when Frontends::CrubyC::ClampExpr::Op::Sub
          wrap_sub(eval_int(value.left, values, width), eval_int(value.right, values, width), width)
        when Frontends::CrubyC::ClampExpr::Op::Neg
          wrap_sub(0_i64, eval_int(value.left, values, width), width)
        else
          0_i64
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
