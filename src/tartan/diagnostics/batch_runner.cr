require "../ir"
require "../limits"
require "../backends/lean4/batch_emitter"
require "./lean_runner"

module Tartan
  module Diagnostics
    # Runs methods as Lean batch modules and isolates a failure by halving the
    # batch instead of falling back to one run per method.
    #
    # A single method is never sent as a batch: the caller verifies it directly,
    # so a failing method costs one run rather than a rejected batch plus a run.
    module BatchRunner
      extend self

      # One Bool per method: true when a batch containing the method was accepted
      # by Lean.  A batch over the byte budget or one the emitter cannot express
      # is split the same way, without starting Lean for the oversized attempt.
      def accepted(
        methods : Array(IR::Method),
        lake : String,
        workspace : String,
        timeout : Time::Span? = nil,
      ) : Array(Bool)
        statuses = Array(Bool).new(methods.size, false)
        split(methods, 0, lake, workspace, timeout, statuses)
        statuses
      end

      # Size of the module a batch would emit, or nil when the emitter cannot
      # express one of its methods.
      def source_bytes(methods : Array(IR::Method)) : Int64?
        Backends::Lean4::BatchEmitter.new(methods).source.bytesize.to_i64
      rescue Backends::Lean4::Emitter::UnsupportedSubtyping
        nil
      end

      private def split(
        methods : Array(IR::Method),
        offset : Int32,
        lake : String,
        workspace : String,
        timeout : Time::Span?,
        statuses : Array(Bool),
      ) : Nil
        return if methods.size < 2
        if run_batch(methods, lake, workspace, timeout)
          methods.size.times { |index| statuses[offset + index] = true }
        else
          middle = methods.size // 2
          split(methods[0...middle], offset, lake, workspace, timeout, statuses)
          split(methods[middle..], offset + middle, lake, workspace, timeout, statuses)
        end
      end

      private def run_batch(
        methods : Array(IR::Method),
        lake : String,
        workspace : String,
        timeout : Time::Span?,
      ) : Bool
        batch = Backends::Lean4::BatchEmitter.new(methods)
        limit = Limits.max_batch_bytes
        return false if limit && batch.source.bytesize.to_i64 > limit
        File.tempfile("tartan-batch", ".lean") do |file|
          file.print batch.source
          file.flush
          return LeanRunner.run(
            lake, file.path, workspace, timeout,
            limit: limit, limit_env: Limits::MAX_BATCH_BYTES_ENV,
          ).success?
        end
        false
      rescue Backends::Lean4::Emitter::UnsupportedSubtyping
        false
      end
    end
  end
end
