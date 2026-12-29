require "json"

require "./ir"
require "./diagnostics"
require "./coverage"
require "./premises"

module Tartan
  # SARIF 2.1.0 output for editors and CI.  The SARIF log carries the same
  # diagnostic codes as `--format json`, mapped to rules, levels and locations
  # an editor understands.  The mapping is documented in DIAGNOSTICS.md.
  module SARIF
    extend self

    SCHEMA  = "https://json.schemastore.org/sarif-2.1.0.json"
    VERSION = "2.1.0"

    DIAGNOSTIC_RULES = {
      "lean.unsolved_goals"          => "Lean left goals unsolved",
      "lean.tactic_error"            => "A Lean tactic failed",
      "lean.type_mismatch"           => "Lean rejected a type mismatch",
      "lean.timeout"                 => "Lean timed out",
      "lean.error"                   => "Lean reported an error",
      "lean.warning"                 => "Lean reported a warning",
      "tartan.unsupported_subtyping" => "The emitter cannot express this subtyping obligation",
      "tartan.search_limit_exceeded" => "The proof search reached its limit",
      "tartan.refuted_obligation"    => "The obligation is false",
      "tartan.vacuous_goal"          => "The goal says nothing and was not checked",
      "tartan.tautological_premises" => "The premises restate the goal and prove nothing",
      "tartan.parse_error"           => "The input could not be parsed",
      "tartan.toolchain_error"       => "The Lean toolchain is missing or broken",
      "tartan.io_error"              => "The input could not be read",
      "tartan.internal_error"        => "TARTAN hit an internal error",
      "tartan.open_premise"          => "A premise the run could not discharge",
      "tartan.premise_violated"      => "The running program disagrees with a premise",
      "tartan.cutoff"                => "TARTAN stopped before checking this method",
      "tartan.declaration_missing"   => "A declaration names a method the source does not define",
    }

    # One SARIF result before it is written as JSON.
    struct Result
      getter rule_id : String
      getter level : String
      getter message : String
      getter file : String?
      getter line : Int32?
      getter column : Int32?
      getter properties : Hash(String, String)
      getter trace : Array(String)

      def initialize(
        @rule_id : String,
        @level : String,
        @message : String,
        @file : String? = nil,
        @line : Int32? = nil,
        @column : Int32? = nil,
        @properties : Hash(String, String) = {} of String => String,
        @trace : Array(String) = [] of String,
      )
      end
    end

    # A log for one or more method reports and the cutoffs of the same run.
    def log(
      reports : Array(Tuple(String?, Diagnostics::Report)) = [] of Tuple(String?, Diagnostics::Report),
      cutoffs : Array(IR::CutoffEvent) = [] of IR::CutoffEvent,
      properties : Hash(String, String) = {} of String => String,
    ) : String
      results = [] of Result
      reports.each do |symbol, report|
        report.diagnostics.each { |diagnostic| results << result_for(diagnostic, symbol) }
        report.hypotheses.each { |hypothesis| results << result_for(hypothesis, symbol) }
      end
      cutoffs.each { |cutoff| results << result_for(cutoff) }
      build(results, properties)
    end

    # A log built from results a caller already mapped.  `tartan report` uses
    # this so one run keeps one set of rules across every file.
    def from_results(
      results : Array(Result),
      properties : Hash(String, String) = {} of String => String,
    ) : String
      build(results, properties)
    end

    def from_cutoffs(
      cutoffs : Array(IR::CutoffEvent),
      properties : Hash(String, String) = {} of String => String,
    ) : String
      log(cutoffs: cutoffs, properties: properties)
    end

    def from_coverage(report : Coverage::Report) : String
      results = report.methods.compact_map { |entry| coverage_result(entry) }
      summary = report.summary
      properties = {
        "schema_version"  => Coverage::SCHEMA_VERSION.to_s,
        "total_methods"   => summary.total_methods.to_s,
        "proven"          => summary.proven.to_s,
        "conditional"     => summary.conditional.to_s,
        "refuted"         => summary.refuted.to_s,
        "cutoff"          => summary.cutoff.to_s,
        "effective_ratio" => summary.effective_proven_ratio.to_s,
      }
      build(results, properties)
    end

    private def coverage_result(entry : Coverage::Entry) : Result?
      case entry.verdict
      when "refuted"
        Result.new(
          "tartan.refuted_obligation",
          "error",
          "method #{entry.symbol} is refuted",
          file: entry.file,
          properties: {"symbol" => entry.symbol, "verdict" => entry.verdict},
        )
      when "cutoff"
        coverage_cutoff_result(entry)
      end
    end

    private def coverage_cutoff_result(entry : Coverage::Entry) : Result
      reason = entry.cutoff_reason
      hint = reason.try { |token| IR::CutoffReason.from_token?(token).try(&.hint) }
      properties = {"symbol" => entry.symbol, "verdict" => entry.verdict}
      if hint
        properties["hint"] = hint
      end
      message = "method #{entry.symbol} was cut off"
      message = "#{message}: #{hint}" if hint
      Result.new(reason || "tartan.cutoff", "warning", message, file: entry.file, properties: properties)
    end

    def from_premises(
      file : String,
      report : Premises::Runner::Report,
      cutoffs : Array(IR::CutoffEvent) = [] of IR::CutoffEvent,
    ) : String
      results = [] of Result
      report.checks.each do |check|
        next unless check.outcome.violated?
        premise = check.premise
        message = "premise #{premise.qualified} : #{premise.type_name} violated"
        message = "#{message} (actual #{check.actual})" unless check.actual.empty?
        results << Result.new(
          "tartan.premise_violated",
          "error",
          message,
          file: file,
          properties: {"symbol" => premise.symbol, "premise" => premise.qualified},
        )
      end
      cutoffs.each { |cutoff| results << result_for(cutoff) }
      build(results, {"file" => file})
    end

    private def result_for(diagnostic : Diagnostics::Diagnostic, symbol : String?) : Result
      properties = {} of String => String
      if symbol
        properties["symbol"] = symbol
      end
      if goal = diagnostic.goal
        properties["goal"] = goal
      end
      if witness = diagnostic.witness
        properties["witness"] = witness
      end
      Result.new(
        diagnostic.code,
        level_for(diagnostic.severity),
        diagnostic.message,
        file: diagnostic.file,
        line: positive(diagnostic.line),
        column: positive(diagnostic.column),
        properties: properties,
        trace: diagnostic.trace,
      )
    end

    private def result_for(hypothesis : IR::Hypothesis, symbol : String?) : Result
      properties = {
        "id"        => hypothesis.id,
        "symbol"    => hypothesis.symbol,
        "contract"  => hypothesis.contract,
        "lean_prop" => hypothesis.lean_prop,
      }
      if symbol
        properties["method"] = symbol
      end
      Result.new(
        "tartan.open_premise",
        "note",
        "#{hypothesis.symbol}: #{hypothesis.contract}",
        properties: properties,
      )
    end

    private def result_for(cutoff : IR::CutoffEvent) : Result
      span = cutoff.span
      Result.new(
        cutoff.reason.to_token,
        "warning",
        "#{cutoff.symbol}: #{cutoff.message}",
        file: span.try(&.file),
        line: span.try { |source_span| positive(source_span.start_line) },
        column: span.try { |source_span| positive(source_span.start_column) },
        properties: {"symbol" => cutoff.symbol, "hint" => cutoff.reason.hint},
      )
    end

    private def positive(value : Int32?) : Int32?
      return unless value
      value > 0 ? value : nil
    end

    private def level_for(severity : String) : String
      case severity
      when "error"   then "error"
      when "warning" then "warning"
      else                "note"
      end
    end

    private def rule_description(id : String) : String
      DIAGNOSTIC_RULES[id]? || IR::CutoffReason.from_token?(id).try { |reason| "Cutoff: #{reason.hint}" } || "TARTAN diagnostic"
    end

    private def build(results : Array(Result), properties : Hash(String, String)) : String
      rules = results.map(&.rule_id)
      rules.uniq!
      rules.sort!
      JSON.build do |json|
        json.object do
          json.field "$schema", SCHEMA
          json.field "version", VERSION
          json.field "runs" do
            json.array { write_run(json, results, rules, properties) }
          end
        end
      end
    end

    private def write_run(
      json : JSON::Builder,
      results : Array(Result),
      rules : Array(String),
      properties : Hash(String, String),
    ) : Nil
      json.object do
        write_driver(json, rules)
        json.field "results" do
          json.array { results.each { |result| write_result(json, result) } }
        end
        write_properties(json, properties, [] of String) unless properties.empty?
      end
    end

    private def write_driver(json : JSON::Builder, rules : Array(String)) : Nil
      json.field "tool" do
        json.object do
          json.field "driver" do
            json.object do
              json.field "name", "tartan"
              json.field "version", Tartan::VERSION
              json.field "rules" do
                json.array { rules.each { |id| write_rule(json, id) } }
              end
            end
          end
        end
      end
    end

    private def write_rule(json : JSON::Builder, id : String) : Nil
      json.object do
        json.field "id", id
        json.field "shortDescription" do
          json.object { json.field "text", rule_description(id) }
        end
      end
    end

    private def write_result(json : JSON::Builder, result : Result) : Nil
      json.object do
        json.field "ruleId", result.rule_id
        json.field "level", result.level
        json.field "message" do
          json.object { json.field "text", result.message }
        end
        write_location(json, result) if result.file
        write_properties(json, result.properties, result.trace) unless result.properties.empty? && result.trace.empty?
      end
    end

    private def write_location(json : JSON::Builder, result : Result) : Nil
      json.field "locations" do
        json.array do
          json.object do
            json.field "physicalLocation" do
              json.object do
                json.field "artifactLocation" do
                  json.object { json.field "uri", result.file }
                end
                write_region(json, result) if result.line
              end
            end
          end
        end
      end
    end

    private def write_region(json : JSON::Builder, result : Result) : Nil
      json.field "region" do
        json.object do
          json.field "startLine", result.line
          json.field "startColumn", result.column || 1
        end
      end
    end

    private def write_properties(json : JSON::Builder, properties : Hash(String, String), trace : Array(String)) : Nil
      json.field "properties" do
        json.object do
          properties.each { |key, value| json.field key, value }
          unless trace.empty?
            json.field "trace" do
              json.array { trace.each { |line| json.string(line) } }
            end
          end
        end
      end
    end
  end
end
