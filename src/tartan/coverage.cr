require "json"

require "./ir"
require "./frontends/crystal"

module Tartan
  # Coverage accounting for a frontend run.
  #
  # A method is proven, conditional, refuted or cut off.  The buckets are
  # exhaustive over the methods in scope, so the report can be diffed between
  # runs and a coverage regression fails CI the same way a proof regression
  # does.
  #
  # The report and the baseline are the same document (`schema_version` 4):
  # `--write-baseline` stores exactly what `--format json` prints, so there is
  # one format to keep honest.
  module Coverage
    SCHEMA_VERSION = 4

    # One method's verdict.  The unit of the report and of the baseline diff.
    struct Entry
      getter file : String
      getter symbol : String
      getter verdict : String
      getter unproven_hypotheses : Int32
      getter cutoff_reason : String?

      def initialize(
        @file : String,
        @symbol : String,
        @verdict : String,
        @unproven_hypotheses : Int32 = 0,
        @cutoff_reason : String? = nil,
      )
      end

      # Identity inside the baseline.  `symbol` carries the owner, so two
      # classes with the same method name stay apart.
      def key : Tuple(String, String)
        {@file, @symbol}
      end

      def cutoff? : Bool
        @verdict == "cutoff"
      end

      # The same verdict with the premise count the merge settled on, and a
      # reason only where a cutoff can carry one.
      def reasoned(hypotheses : Int32) : Entry
        with_reason(cutoff? ? @cutoff_reason : nil, hypotheses)
      end

      def with_reason(reason : String?, hypotheses : Int32) : Entry
        Entry.new(@file, @symbol, @verdict, hypotheses, reason)
      end

      # Confidence order used by the diff: proven > conditional > cutoff >
      # refuted.  A lower rank than the baseline is a regression.
      def rank : Int32
        case @verdict
        when "proven"      then 3
        when "conditional" then 2
        when "cutoff"      then 1
        when "refuted"     then 0
        else                    -1
        end
      end

      # Reasons that only say a proof was not reached.  A method can carry both
      # one of them and a reason that names the construct it stopped at, and the
      # second is what a reader can act on.
      FALLBACK_REASONS = {
        IR::CutoffReason::SearchLimitExceeded.to_token,
        IR::CutoffReason::MissingContract.to_token,
      }

      # One run can report a method twice: Lean gave it a verdict, and the
      # frontend recorded a cutoff inside its body.  Those are two axes about one
      # method, so they collapse into one entry.
      #
      # A cutoff is the absence of a verdict, not a worse one: it says the body
      # was only partly read, while `proven` says the type the method carries was
      # proved, and Lean proves the type without looking at the body.  So a proof
      # stands and the entry keeps it.  When neither side has a proof, the reason
      # that names the construct is the one kept.
      def self.merge(one : Entry, other : Entry) : Entry
        hypotheses = one.unproven_hypotheses > other.unproven_hypotheses ? one.unproven_hypotheses : other.unproven_hypotheses
        # Two proofs for one method: keep the weaker claim.
        return (one.rank <= other.rank ? one : other).reasoned(hypotheses) unless one.cutoff? || other.cutoff?
        proof = one.cutoff? ? other : one
        return proof.reasoned(hypotheses) unless proof.cutoff?
        reason = [one.cutoff_reason, other.cutoff_reason].compact.min_by? do |candidate|
          {FALLBACK_REASONS.includes?(candidate) ? 1 : 0, candidate}
        end
        proof.with_reason(reason, hypotheses)
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "file", @file
          json.field "symbol", @symbol
          json.field "verdict", @verdict
          json.field "unproven_hypotheses", @unproven_hypotheses
          json.field "cutoff_reason", @cutoff_reason
        end
      end

      def self.from_json(object : JSON::Any) : Entry
        Entry.new(
          file: object["file"].as_s,
          symbol: object["symbol"].as_s,
          verdict: object["verdict"].as_s,
          unproven_hypotheses: object["unproven_hypotheses"]?.try(&.as_i) || 0,
          cutoff_reason: object["cutoff_reason"]?.try(&.as_s?),
        )
      end
    end

    # Aggregates over the entries.  Every cutoff reason appears even at zero, so
    # a missing key never hides a regression.
    struct Summary
      getter total_methods : Int32
      getter proven : Int32
      getter conditional : Int32
      getter refuted : Int32
      getter cutoff : Int32
      getter unproven_hypotheses_total : Int32
      getter proven_ratio : Float64
      getter effective_proven_ratio : Float64
      getter cutoffs_by_reason : Hash(String, Int32)

      def initialize(
        @total_methods : Int32,
        @proven : Int32,
        @conditional : Int32,
        @refuted : Int32,
        @cutoff : Int32,
        @unproven_hypotheses_total : Int32,
        @proven_ratio : Float64,
        @effective_proven_ratio : Float64,
        @cutoffs_by_reason : Hash(String, Int32),
      )
      end

      def self.build(entries : Array(Entry)) : Summary
        tally = Tally.new
        entries.each { |entry| tally.add(entry) }
        total = entries.size
        Summary.new(
          total_methods: total,
          proven: tally.proven,
          conditional: tally.conditional,
          refuted: tally.refuted,
          cutoff: tally.cutoff,
          unproven_hypotheses_total: tally.unproven,
          proven_ratio: ratio(tally.proven, total),
          effective_proven_ratio: ratio(tally.proven + tally.conditional, total),
          cutoffs_by_reason: tally.reasons,
        )
      end

      private def self.ratio(count : Int32, total : Int32) : Float64
        return 0.0 if total <= 0
        ((count.to_f / total) * 10_000).round / 10_000
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "total_methods", @total_methods
          json.field "proven", @proven
          json.field "conditional", @conditional
          json.field "refuted", @refuted
          json.field "cutoff", @cutoff
          json.field "unproven_hypotheses_total", @unproven_hypotheses_total
          json.field "proven_ratio", @proven_ratio
          json.field "effective_proven_ratio", @effective_proven_ratio
          json.field "cutoffs_by_reason" do
            json.object { @cutoffs_by_reason.each { |reason, count| json.field reason, count } }
          end
        end
      end
    end

    # Mutable counters behind `Summary.build`.
    class Tally
      getter proven = 0
      getter conditional = 0
      getter refuted = 0
      getter cutoff = 0
      getter unproven = 0
      getter reasons : Hash(String, Int32)

      def initialize
        @reasons = IR::CutoffReason.values.to_h { |reason| {reason.to_token, 0} }
      end

      def add(entry : Entry) : Nil
        case entry.verdict
        when "proven"      then @proven += 1
        when "conditional" then @conditional += 1
        when "refuted"     then @refuted += 1
        when "cutoff"
          @cutoff += 1
          if reason = entry.cutoff_reason
            @reasons[reason] = (@reasons[reason]? || 0) + 1
          end
        end
        # A cutoff can carry premises too: a method whose premises only restate
        # its goal is a cutoff, and dropping its premises here would hide them.
        @unproven += entry.unproven_hypotheses
      end
    end

    # One coverage report for one run over one or more files.
    class Report
      getter summary : Summary

      # Sorted by `(file, symbol)`, so two runs over the same source produce the
      # same bytes.
      getter methods : Array(Entry)

      # Cutoff events for the text output; they are not part of the JSON, which
      # carries counts only.
      getter events : Array(IR::CutoffEvent)
      getter file_events : Array(IR::CutoffEvent)

      def initialize(
        entries : Array(Entry),
        @events : Array(IR::CutoffEvent) = [] of IR::CutoffEvent,
        @file_events : Array(IR::CutoffEvent) = [] of IR::CutoffEvent,
      )
        @methods = one_per_method(entries).sort_by(&.key)
        @summary = Summary.build(@methods)
      end

      def self.build(entries : Array(Entry)) : Report
        new(entries)
      end

      # One entry per method, whatever a run happened to report: a method can
      # arrive once from a Lean run and once from the cutoff the frontend
      # recorded inside it, and counting both would make `total_methods` a count
      # of diagnostics.
      private def one_per_method(entries : Array(Entry)) : Array(Entry)
        merged = {} of Tuple(String, String) => Entry
        entries.each do |entry|
          existing = merged[entry.key]?
          merged[entry.key] = existing ? Entry.merge(existing, entry) : entry
        end
        merged.values
      end

      def total_methods : Int32
        @summary.total_methods
      end

      def proven : Int32
        @summary.proven
      end

      def conditional : Int32
        @summary.conditional
      end

      def refuted : Int32
        @summary.refuted
      end

      def cutoff : Int32
        @summary.cutoff
      end

      def unproven_hypotheses_total : Int32
        @summary.unproven_hypotheses_total
      end

      def proven_ratio : Float64
        @summary.proven_ratio
      end

      def effective_proven_ratio : Float64
        @summary.effective_proven_ratio
      end

      def cutoffs_by_reason : Hash(String, Int32)
        @summary.cutoffs_by_reason
      end

      # Entries grouped by file, which is how the diff scopes a ratio change to
      # the files both runs know about.
      def by_file : Hash(String, Array(Entry))
        @methods.group_by(&.file)
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "schema_version", SCHEMA_VERSION
          json.field "summary" { @summary.to_json(json) }
          json.field "methods" do
            json.array { @methods.each(&.to_json(json)) }
          end
        end
      end

      def to_json : String
        JSON.build { |json| to_json(json) }
      end

      def to_pretty_json : String
        JSON.build(indent: "  ") { |json| to_json(json) }
      end

      # The stored `summary` is informational: it is recomputed from `methods`,
      # so a stale or hand-edited summary cannot skew a gate.
      def self.from_json(string : String) : Report
        object = JSON.parse(string)
        methods = object["methods"].as_a.map { |entry| Entry.from_json(entry) }
        new(methods)
      end

      def to_text(file : String) : String
        String.build do |io|
          io << "tartan coverage " << file << '\n'
          write_counts(io)
          write_reasons(io)
          write_events(io)
          write_file_events(io)
        end
      end

      private def write_counts(io : IO) : Nil
        row(io, "total methods", @summary.total_methods)
        row(io, "proven", @summary.proven)
        row(io, "conditional", @summary.conditional)
        row(io, "refuted", @summary.refuted)
        row(io, "cutoff", @summary.cutoff)
        row(io, "unproven hypotheses", @summary.unproven_hypotheses_total)
        io << "  " << "proven ratio".ljust(21) << @summary.proven_ratio << '\n'
        io << "  " << "effective ratio".ljust(21) << @summary.effective_proven_ratio << '\n'
      end

      private def write_reasons(io : IO) : Nil
        io << "  cutoffs by reason\n"
        @summary.cutoffs_by_reason.each { |reason, count| io << "    " << reason.ljust(30) << count << '\n' }
      end

      private def write_events(io : IO) : Nil
        return if @events.empty?
        io << "  cutoffs\n"
        @events.each { |event| write_event(io, event) }
      end

      private def write_file_events(io : IO) : Nil
        return if @file_events.empty?
        io << "  file cutoffs\n"
        @file_events.each { |event| write_event(io, event) }
      end

      private def write_event(io : IO, event : IR::CutoffEvent) : Nil
        io << "    " << event << '\n'
        io << "      hint: " << event.reason.hint << '\n'
      end

      private def row(io : IO, label : String, value : Int32) : Nil
        io << "  " << label.ljust(21) << value << '\n'
      end
    end
  end
end
