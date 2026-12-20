require "../coverage"
require "../backends/lean4/batch_emitter"
require "../diagnostics/verifier"
require "../diagnostics/lean_runner"
require "../certificate"
require "../cache"
require "../limits"

module Tartan
  module Coverage
    # Wall-clock caps so one hung tactic cannot hang the whole run.
    struct Timeouts
      getter batch : Time::Span
      getter method : Time::Span

      def initialize(@batch : Time::Span = 120.seconds, @method : Time::Span = 60.seconds)
      end

      # A single `--timeout` value applies to both runs.
      def self.of(seconds : Float64?) : Timeouts
        return new unless seconds
        span = seconds.seconds
        new(span, span)
      end
    end

    # Proves every method of one file with one Lean run.
    #
    # The batch module is optimistic: all methods in one namespace each, one
    # `lake env lean` invocation.  If anything at all fails, the file is re-run
    # method by method, which is slower but attributes every diagnostic to the
    # method it belongs to.  The verdicts are the same either way, which is what
    # lets the fast path be optional.
    class BatchVerifier
      CUTOFF_REASON = IR::CutoffReason::SearchLimitExceeded.to_token
      # A method with no goal at all, or one whose premises only restate its goal,
      # is not a limit of the proof search: the missing piece is a type, so that
      # is the reason the report names.
      HOLLOW_REASON = IR::CutoffReason::MissingContract.to_token

      def initialize(@lake : String, @workspace : String = Diagnostics::Verifier.project_dir)
      end

      # One entry per method, plus one per cutoff the frontend recorded.
      def verify(
        file : String,
        methods : Array(IR::Method),
        cutoffs : Array(IR::CutoffEvent),
        timeouts : Timeouts = Timeouts.new,
      ) : Array(Entry)
        entries = cutoffs.map do |cutoff|
          Entry.new(file, cutoff.symbol, "cutoff", 0, cutoff.reason.to_token)
        end
        # A method that says nothing never joins the batch: Lean would accept the
        # module and the report would count it as proven.
        methods = without_hollow(file, methods, entries)
        methods = without_oversized(file, methods, entries)
        methods = with_cache(file, methods, entries)
        return entries if methods.empty?
        prove(file, methods, entries, timeouts)
        entries
      end

      private def prove(
        file : String,
        methods : Array(IR::Method),
        entries : Array(Entry),
        timeouts : Timeouts,
      ) : Nil
        if run_batch(methods, timeouts)
          methods.each do |method|
            entries << Entry.new(file, method.symbol, verdict_for(method), method.hypotheses.size)
            remember(method)
          end
          return
        end

        methods.each { |method| entries << verify_single(file, method, timeouts) }
      end

      # Reads the answers that exist and returns the methods still to prove.
      private def with_cache(file : String, methods : Array(IR::Method), entries : Array(Entry)) : Array(IR::Method)
        return methods unless Cache.enabled?
        methods.select do |method|
          cached = Cache.fetch(Cache.key(method, @workspace, @lake))
          entries << entry_from(file, method, cached) if cached
          cached.nil?
        end
      end

      private def entry_from(file : String, method : IR::Method, cached : Diagnostics::Report) : Entry
        reason = cached.verdict.cutoff? ? CUTOFF_REASON : nil
        Entry.new(file, method.symbol, cached.verdict.to_token, method.hypotheses.size, reason)
      end

      # A batch that Lean accepted proves every method in it, so the answer can
      # be kept without asking again.
      private def remember(method : IR::Method) : Nil
        return unless Cache.enabled?
        report = Diagnostics::Report.new([] of Diagnostics::Diagnostic, method.hypotheses)
        Cache.store(Cache.key(method, @workspace, @lake), report, @workspace)
      end

      # Methods whose IR exceeds the node budget never enter a batch module:
      # the emitter itself would have to walk the same tree.
      private def without_oversized(file : String, methods : Array(IR::Method), entries : Array(Entry)) : Array(IR::Method)
        limit = Limits.max_ir_nodes
        return methods unless limit
        allowed, oversized = methods.partition { |method| IR::Size.method_nodes(method) <= limit }
        oversized.each do |method|
          entries << Entry.new(file, method.symbol, "cutoff", method.hypotheses.size, CUTOFF_REASON)
        end
        allowed
      end

      # Drops the methods with nothing to prove, recording each as a cutoff.
      private def without_hollow(file : String, methods : Array(IR::Method), entries : Array(Entry)) : Array(IR::Method)
        proven, hollow = methods.partition { |method| !hollow?(method) }
        hollow.each do |method|
          entries << Entry.new(file, method.symbol, "cutoff", method.hypotheses.size, HOLLOW_REASON)
        end
        proven
      end

      # A goal of `Top` is met by everything, and premises that restate the goal
      # assume what they prove.  Neither can become a verdict.
      private def hollow?(method : IR::Method) : Bool
        Diagnostics::Verifier.vacuous?(method) || Diagnostics::Verifier.tautological?(method)
      end

      # The batch succeeded only when Lean accepted the whole module.
      private def run_batch(methods : Array(IR::Method), timeouts : Timeouts) : Bool
        batch = Backends::Lean4::BatchEmitter.new(methods)
        if limit = Limits.max_proof_bytes
          return false if batch.source.bytesize.to_i64 > limit
        end
        File.tempfile("tartan-batch", ".lean") do |file|
          file.print batch.source
          file.flush
          result = Diagnostics::LeanRunner.run(@lake, file.path, @workspace, timeouts.batch)
          return result.success?
        end
        false
      rescue Backends::Lean4::Emitter::UnsupportedSubtyping
        # A pair the emitter cannot prove fails the whole batch; isolate it.
        false
      end

      private def verify_single(file : String, method : IR::Method, timeouts : Timeouts) : Entry
        report = Diagnostics::Verifier.verify(method, @lake, @workspace, timeout: timeouts.method)
        case report.exit_code
        when 1
          # Lean rejected a module we believed correct.  That is a refutation
          # only when the obligation is known false; otherwise it says the
          # emitter or a premise is wrong, which is not evidence about the code.
          if Certificate.refutable?(method.body.static_type, method.return_type)
            return Entry.new(file, method.symbol, "refuted", method.hypotheses.size)
          end
          Entry.new(file, method.symbol, "cutoff", method.hypotheses.size, CUTOFF_REASON)
        when 2 then Entry.new(file, method.symbol, "cutoff", method.hypotheses.size, CUTOFF_REASON)
        else        Entry.new(file, method.symbol, verdict_for(method), method.hypotheses.size)
        end
      rescue Backends::Lean4::Emitter::UnsupportedSubtyping
        verdict = Certificate.refutable?(method.body.static_type, method.return_type) ? "refuted" : "cutoff"
        Entry.new(file, method.symbol, verdict, method.hypotheses.size, verdict == "cutoff" ? CUTOFF_REASON : nil)
      end

      # A method with an open premise is conditional, whether it was proven in
      # the batch or on its own.
      private def verdict_for(method : IR::Method) : String
        method.conditional? ? "conditional" : "proven"
      end
    end
  end
end
