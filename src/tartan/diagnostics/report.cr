require "json"
require "./diagnostic"
require "./assumption"
require "../ir"
require "../contracts/declarations"

module Tartan
  module Diagnostics
    # The four-valued verdict of a verification run (ADR 0002).
    #
    # `conditional` is not a weaker `proven`: it means the obligation holds only
    # under premises the run could not discharge, and the premises travel with
    # the report so a reader can see exactly what was assumed.
    enum Verdict
      Proven
      Conditional
      Refuted
      Cutoff

      def to_token : String
        case self
        in .proven?      then "proven"
        in .conditional? then "conditional"
        in .refuted?     then "refuted"
        in .cutoff?      then "cutoff"
        end
      end

      # The inverse of `to_token`, for a report read back from the cache.
      def self.from_token(token : String) : Verdict
        case token
        when "proven"      then Proven
        when "conditional" then Conditional
        when "refuted"     then Refuted
        when "cutoff"      then Cutoff
        else                    raise ArgumentError.new("unknown verdict: #{token}")
        end
      end
    end

    # The versioned diagnostics report printed by `tartan verify`.
    class Report
      SCHEMA_VERSION = 3

      getter diagnostics : Array(Diagnostic)
      getter hypotheses : Array(IR::Hypothesis)
      getter verdict : Verdict
      getter declarations : Contracts::Declarations::Usage?
      getter assumptions : Array(Assumption)
      getter observed : Bool?

      def initialize(
        @diagnostics : Array(Diagnostic) = [] of Diagnostic,
        @hypotheses : Array(IR::Hypothesis) = [] of IR::Hypothesis,
        verdict : Verdict? = nil,
        @declarations : Contracts::Declarations::Usage? = nil,
        @assumptions : Array(Assumption) = [] of Assumption,
        @observed : Bool? = nil,
      )
        @verdict = verdict || derive
      end

      def with_declarations(usage : Contracts::Declarations::Usage) : Report
        Report.new(@diagnostics, @hypotheses, @verdict, usage, @assumptions, @observed)
      end

      def with_assumptions(list : Array(Assumption)) : Report
        Report.new(@diagnostics, @hypotheses, @verdict, @declarations, list, @observed)
      end

      def with_observed(value : Bool?) : Report
        Report.new(@diagnostics, @hypotheses, @verdict, @declarations, @assumptions, value)
      end

      def error? : Bool
        @diagnostics.any?(&.error?)
      end

      # Exit codes: 0 for proven or conditional, 1 for a refuted goal, 2 for a
      # cutoff, which is an execution limit rather than a judgement.
      def exit_code : Int32
        case @verdict
        in .cutoff?                then 2
        in .refuted?               then 1
        in .proven?, .conditional? then 0
        end
      end

      def external_assumptions : Array(Assumption)
        @assumptions.select(&.external?)
      end

      # A proof that leans on a gem signature is never an unconditional proof.
      def verdict_text : String
        return "proven assuming external signature" if @verdict.proven? && !external_assumptions.empty?
        @verdict.to_token
      end

      def to_json : String
        String.build do |io|
          JSON.build(io) do |json|
            json.object do
              json.field "version", SCHEMA_VERSION
              json.field "verdict", @verdict.to_token
              json.field "verdict_text", verdict_text if verdict_text != @verdict.to_token
              json.field "observed", @observed unless @observed.nil?
              write_diagnostics(json)
              write_hypotheses(json)
              write_declarations(json)
              write_assumptions(json)
            end
          end
        end
      end

      private def write_diagnostics(json : JSON::Builder) : Nil
        json.field "diagnostics" do
          json.array do
            @diagnostics.each(&.to_json(json))
          end
        end
      end

      private def write_hypotheses(json : JSON::Builder) : Nil
        json.field "hypotheses" do
          json.array do
            @hypotheses.each { |hypothesis| write_hypothesis(json, hypothesis) }
          end
        end
      end

      private def write_assumptions(json : JSON::Builder) : Nil
        json.field "assumptions" do
          json.array do
            @assumptions.each(&.to_json(json))
          end
        end
      end

      def to_text : String
        if @diagnostics.empty? && @hypotheses.empty? && @assumptions.empty?
          io = String.build do |builder|
            builder << "No diagnostics.\nVerdict: " << @verdict.to_token << ".\n"
            write_observed(builder)
          end
          return io
        end
        String.build do |io|
          @diagnostics.each { |diagnostic| write_text(io, diagnostic) }
          write_verdict(io)
        end
      end

      private def derive : Verdict
        return Verdict::Cutoff if @diagnostics.any? { |diagnostic| diagnostic.error? && diagnostic.code.starts_with?("tartan.") }
        return Verdict::Refuted if error?
        return Verdict::Conditional unless @hypotheses.empty?
        Verdict::Proven
      end

      private def write_declarations(json : JSON::Builder) : Nil
        return unless usage = @declarations
        json.field "declarations" do
          usage.to_json(json)
        end
      end

      private def write_verdict(io : IO) : Nil
        io << "Verdict: " << verdict_text
        io << " (" << @hypotheses.size << " open " << (@hypotheses.size == 1 ? "premise" : "premises") << ')' unless @hypotheses.empty?
        io << ".\n"
        @hypotheses.each do |hypothesis|
          io << "  assumes " << hypothesis.symbol << " : " << hypothesis.lean_prop << '\n'
        end
        @assumptions.each do |assumption|
          io << "  assuming: " << assumption.source << " " << assumption.reference
          write_assumption_provenance(io, assumption) if assumption.external?
          io << '\n'
        end
        write_observed(io)
      end

      private def write_observed(io : IO) : Nil
        return if @observed.nil?
        io << "Observed in tests: " << (@observed ? "yes" : "no") << '\n'
      end

      private def write_assumption_provenance(io : IO, assumption : Assumption) : Nil
        io << " (gem=" << assumption.gem
        io << ", version=" << assumption.version
        io << ", file=" << assumption.file
        io << ", digest=" << assumption.digest
        io << ", status=" << assumption.status << ')'
      end

      private def write_hypothesis(json : JSON::Builder, hypothesis : IR::Hypothesis) : Nil
        json.object do
          json.field "id", hypothesis.id
          json.field "provider", hypothesis.provider
          json.field "symbol", hypothesis.symbol
          json.field "contract", hypothesis.contract
          json.field "lean_prop", hypothesis.lean_prop
        end
      end

      private def write_text(io : IO, diagnostic : Diagnostic) : Nil
        if location = diagnostic.location
          io << location << ": "
        end
        io << diagnostic.severity << " [" << diagnostic.code << "] " << diagnostic.message << '\n'
        write_goal(io, diagnostic.goal)
        write_trace(io, diagnostic.trace)
        write_witness(io, diagnostic.witness)
      end

      private def write_goal(io : IO, goal : String?) : Nil
        return unless goal
        goal.each_line { |line| io << "  " << line << '\n' }
      end

      private def write_trace(io : IO, trace : Array(String)) : Nil
        return if trace.empty?
        io << "  trace:\n"
        trace.each { |line| io << "    " << line << '\n' }
      end

      private def write_witness(io : IO, witness : String?) : Nil
        return unless witness
        io << "  witness: " << witness << '\n'
      end
    end
  end
end
