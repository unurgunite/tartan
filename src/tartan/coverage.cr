require "./ir"
require "./frontends/crystal"

module Tartan
  # Coverage accounting for a frontend run.
  #
  # A method is proven, conditional, refuted or cut off.  The buckets are
  # exhaustive over the methods in scope, so the report can be diffed between
  # runs and a coverage regression fails CI the same way a proof regression
  # does.
  module Coverage
    SCHEMA_VERSION = 2

    # One coverage report for one file.
    class Report
      getter total_methods : Int32
      getter proven : Int32
      getter conditional : Int32
      getter refuted : Int32
      getter cutoff : Int32
      getter contracted_methods : Int32
      getter unproven_hypotheses_total : Int32
      getter cutoffs_by_reason : Hash(String, Int32)
      getter events : Array(IR::CutoffEvent)
      getter file_events : Array(IR::CutoffEvent)

      def initialize(
        @total_methods : Int32,
        @proven : Int32,
        @conditional : Int32,
        @refuted : Int32,
        @cutoff : Int32,
        @contracted_methods : Int32,
        @unproven_hypotheses_total : Int32,
        @cutoffs_by_reason : Hash(String, Int32),
        @events : Array(IR::CutoffEvent),
        @file_events : Array(IR::CutoffEvent),
      )
      end

      # Builds a report from a frontend run.  Only the cutoff bucket can be
      # non-zero here, because `verify` proves one method at a time.
      def self.for(result : Frontends::Crystal::Result) : Report
        new(
          total_methods: result.defs,
          proven: 0,
          conditional: 0,
          refuted: 0,
          cutoff: result.cutoffs.size,
          contracted_methods: result.contracted_methods,
          unproven_hypotheses_total: 0,
          cutoffs_by_reason: tally(result.cutoffs),
          events: result.cutoffs,
          file_events: result.file_cutoffs,
        )
      end

      # Every reason appears, so a missing key never hides a regression.
      private def self.tally(events : Array(IR::CutoffEvent)) : Hash(String, Int32)
        tally = IR::CutoffReason.values.to_h { |reason| {reason.to_token, 0} }
        events.each { |event| tally[event.reason.to_token] += 1 }
        tally
      end

      def proven_ratio : Float64
        ratio(proven)
      end

      # Proven or conditional, out of the methods that were actually analysed.
      def effective_proven_ratio : Float64
        analysed = total_methods - cutoff
        return 0.0 if analysed <= 0
        round4((proven + conditional).to_f / analysed)
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "version", SCHEMA_VERSION
          json.field "coverage" do
            json.object do
              json.field "total_methods", total_methods
              json.field "proven", proven
              json.field "conditional", conditional
              json.field "refuted", refuted
              json.field "cutoff", cutoff
              json.field "contracted_methods", contracted_methods
              json.field "unproven_hypotheses_total", unproven_hypotheses_total
              json.field "proven_ratio", proven_ratio
              json.field "effective_proven_ratio", effective_proven_ratio
              json.field "cutoffs_by_reason" do
                json.object { cutoffs_by_reason.each { |reason, count| json.field reason, count } }
              end
            end
          end
        end
      end

      def to_json : String
        JSON.build { |json| to_json(json) }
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
        row(io, "total methods", total_methods)
        row(io, "proven", proven)
        row(io, "conditional", conditional)
        row(io, "refuted", refuted)
        row(io, "cutoff", cutoff)
        row(io, "contracted", contracted_methods)
        row(io, "unproven hypotheses", unproven_hypotheses_total)
        io << "  " << "proven ratio".ljust(21) << proven_ratio << '\n'
        io << "  " << "effective ratio".ljust(21) << effective_proven_ratio << '\n'
      end

      private def write_reasons(io : IO) : Nil
        io << "  cutoffs by reason\n"
        cutoffs_by_reason.each { |reason, count| io << "    " << reason.ljust(28) << count << '\n' }
      end

      private def write_events(io : IO) : Nil
        return if events.empty?
        io << "  cutoffs\n"
        events.each { |event| io << "    " << event << '\n' }
      end

      private def write_file_events(io : IO) : Nil
        return if file_events.empty?
        io << "  file cutoffs\n"
        file_events.each { |event| io << "    " << event << '\n' }
      end

      private def row(io : IO, label : String, value : Int32) : Nil
        io << "  " << label.ljust(21) << value << '\n'
      end

      private def ratio(count : Int32) : Float64
        return 0.0 if total_methods <= 0
        round4(count.to_f / total_methods)
      end

      private def round4(value : Float64) : Float64
        (value * 10_000).round / 10_000
      end
    end
  end
end
