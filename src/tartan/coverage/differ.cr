require "../coverage"

module Tartan
  module Coverage
    # One reason a run is worse than the baseline.
    struct Regression
      getter kind : String
      getter target : String
      getter baseline_value : String
      getter current_value : String
      getter message : String

      def initialize(
        @kind : String,
        @target : String,
        @baseline_value : String,
        @current_value : String,
        @message : String,
      )
      end

      def to_s(io : IO) : Nil
        io << '[' << @kind << "] " << @message
      end
    end

    # Compares a run against the stored baseline.
    #
    # A ratio gate over the whole project punishes new work: a new file full of
    # cutoffs lowers `proven_ratio` even though nothing regressed.  So the
    # ratios are compared over the files both runs know about, and a new method
    # is held to the rules a single method can fail on: it must not be refuted.
    module Differ
      extend self

      EPSILON = 1e-6

      struct Diff
        getter regressions : Array(Regression)
        # Changes that are reported but do not fail the gate, such as a new
        # method that the frontend could not translate.
        getter notes : Array(String)

        def initialize(@regressions : Array(Regression), @notes : Array(String))
        end

        def passed? : Bool
          @regressions.empty?
        end
      end

      def compare(baseline : Report, current : Report) : Diff
        regressions = [] of Regression
        notes = [] of String

        check_new_methods(baseline, current, regressions, notes)
        check_existing_methods(baseline, current, regressions)
        check_summary(baseline, current, regressions)
        check_shared_files(baseline, current, regressions)

        Diff.new(regressions, notes)
      end

      # A method the baseline does not know about may be cut off, that is new
      # work.  It may not be refuted.
      private def check_new_methods(
        baseline : Report,
        current : Report,
        regressions : Array(Regression),
        notes : Array(String),
      ) : Nil
        known = baseline.methods.to_h { |entry| {entry.key, entry} }
        current.methods.each do |entry|
          next if known.has_key?(entry.key)
          if entry.verdict == "refuted"
            regressions << Regression.new(
              "method.new_refuted",
              "#{entry.file}:#{entry.symbol}",
              "absent",
              entry.verdict,
              "#{entry.symbol} is new and refuted",
            )
          elsif entry.verdict == "cutoff"
            notes << "#{entry.file}:#{entry.symbol} is new and cut off"
          end
        end
      end

      private def check_existing_methods(
        baseline : Report,
        current : Report,
        regressions : Array(Regression),
      ) : Nil
        known = baseline.methods.to_h { |entry| {entry.key, entry} }
        current.methods.each do |entry|
          previous = known[entry.key]?
          next unless previous

          regression = method_regression(entry, previous)
          regressions << regression if regression
        end
      end

      private def method_regression(entry : Entry, previous : Entry) : Regression?
        if entry.rank < previous.rank
          return Regression.new(
            "method.verdict_regressed",
            "#{entry.file}:#{entry.symbol}",
            previous.verdict,
            entry.verdict,
            "#{entry.symbol} regressed from #{previous.verdict} to #{entry.verdict}",
          )
        end

        return unless entry.verdict == "conditional"
        return unless entry.unproven_hypotheses > previous.unproven_hypotheses
        Regression.new(
          "method.hypotheses_increased",
          "#{entry.file}:#{entry.symbol}",
          previous.unproven_hypotheses.to_s,
          entry.unproven_hypotheses.to_s,
          "#{entry.symbol} unproven hypotheses grew from #{previous.unproven_hypotheses} to #{entry.unproven_hypotheses}",
        )
      end

      private def check_summary(baseline : Report, current : Report, regressions : Array(Regression)) : Nil
        base = baseline.summary
        curr = current.summary

        if curr.refuted > base.refuted
          regressions << Regression.new(
            "summary.refuted_increased",
            "summary.refuted",
            base.refuted.to_s,
            curr.refuted.to_s,
            "refuted methods grew from #{base.refuted} to #{curr.refuted}",
          )
        end

        if curr.unproven_hypotheses_total > base.unproven_hypotheses_total
          regressions << Regression.new(
            "summary.hypotheses_increased",
            "summary.unproven_hypotheses_total",
            base.unproven_hypotheses_total.to_s,
            curr.unproven_hypotheses_total.to_s,
            "unproven hypotheses grew from #{base.unproven_hypotheses_total} to #{curr.unproven_hypotheses_total}",
          )
        end
      end

      # Ratios are compared over the methods both runs have, so adding a method
      # cannot drop a ratio on its own.  A method that disappeared was counted in
      # the baseline and is a regression in its own right.
      private def check_shared_files(baseline : Report, current : Report, regressions : Array(Regression)) : Nil
        current_index = current.methods.to_h { |entry| {entry.key, entry} }
        baseline.by_file.each do |file, before_entries|
          pairs = before_entries.compact_map { |before| current_index[before.key]?.try { |after| {before, after} } }
          check_removed(file, before_entries, current_index, regressions)
          next if pairs.empty?

          total = pairs.size
          compare_ratio(
            regressions, file, "proven_ratio",
            pairs.count { |before, _after| before.verdict == "proven" },
            pairs.count { |_before, after| after.verdict == "proven" },
            total, total,
          )
          compare_ratio(
            regressions, file, "effective_proven_ratio",
            pairs.count { |before, _after| effective?(before.verdict) },
            pairs.count { |_before, after| effective?(after.verdict) },
            total, total,
          )
        end
      end

      private def check_removed(
        file : String,
        before_entries : Array(Entry),
        current_index : Hash(Tuple(String, String), Entry),
        regressions : Array(Regression),
      ) : Nil
        before_entries.each do |before|
          next if current_index.has_key?(before.key)
          next unless effective?(before.verdict)
          regressions << Regression.new(
            "method.removed",
            "#{file}:#{before.symbol}",
            before.verdict,
            "absent",
            "#{file}:#{before.symbol} was #{before.verdict} and is no longer translated",
          )
        end
      end

      private def effective?(verdict : String) : Bool
        verdict == "proven" || verdict == "conditional"
      end

      private def compare_ratio(
        regressions : Array(Regression),
        file : String,
        name : String,
        before_count : Int32,
        after_count : Int32,
        before_total : Int32,
        after_total : Int32,
      ) : Nil
        before = ratio(before_count, before_total)
        after = ratio(after_count, after_total)
        return if after + EPSILON >= before

        regressions << Regression.new(
          "file.#{name}_dropped",
          file,
          before.round(4).to_s,
          after.round(4).to_s,
          "#{file} #{name} dropped from #{before.round(4)} to #{after.round(4)}",
        )
      end

      private def ratio(count : Int32, total : Int32) : Float64
        return 0.0 if total <= 0
        count.to_f / total
      end
    end
  end
end
