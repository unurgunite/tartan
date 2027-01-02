require "json"

require "./ir"
require "./frontends"
require "./verify"
require "./sarif"

module Tartan
  # One audit artifact for a project.
  #
  # `tartan verify` answers one file at a time and `tartan coverage` folds the
  # verdicts into counts, dropping the premises, the witness and the span.  This
  # module keeps all of them in one document: a CI job uploads it, and a reader
  # with no TARTAN installed can read it.
  #
  # The document carries no timestamp and no absolute path, and its entries are
  # sorted by file, line and symbol, so two runs over one tree are byte equal.
  module Report
    SCHEMA_VERSION = 1

    FORMATS = {"markdown", "json", "sarif"}

    # One method verdict or one file-level cutoff.
    struct Entry
      getter file : String
      getter symbol : String
      getter verdict : String
      getter line : Int32?
      getter column : Int32?
      getter code : String?
      getter message : String?
      getter witness : String?
      getter hypotheses : Array(IR::Hypothesis)
      getter observed : Bool?

      def initialize(
        @file : String,
        @symbol : String,
        @verdict : String,
        @line : Int32? = nil,
        @column : Int32? = nil,
        @code : String? = nil,
        @message : String? = nil,
        @witness : String? = nil,
        @hypotheses : Array(IR::Hypothesis) = [] of IR::Hypothesis,
        @observed : Bool? = nil,
      )
      end

      def location : String
        "#{@file}:#{@line || 1}:#{@column || 1}"
      end

      def cutoff? : Bool
        @verdict == "cutoff"
      end
    end

    # The document, already sorted.  Every format is produced from this one
    # object, so the numbers cannot disagree between them.
    class Document
      getter entries : Array(Entry)

      def initialize(entries : Array(Entry))
        @entries = entries.sort_by { |entry| {entry.file, entry.line || 0, entry.symbol, entry.verdict} }
      end

      # Method counts, in the same shape `tartan coverage` reports.  File-level
      # cutoffs are not methods, so they stay out of the numbers and appear in
      # the entries only.
      def summary : Hash(String, Int32)
        methods = @entries.reject { |entry| entry.symbol == Frontends::Syntax::Frontend::FILE_SYMBOL }
        {
          "methods"     => methods.size,
          "proven"      => methods.count { |entry| entry.verdict == "proven" },
          "conditional" => methods.count { |entry| entry.verdict == "conditional" },
          "refuted"     => methods.count { |entry| entry.verdict == "refuted" },
          "cutoff"      => methods.count(&.cutoff?),
        }
      end

      # 1 for a refutation, 2 for a cutoff, 0 otherwise: the same shape the
      # per-method reports use.
      def exit_code : Int32
        return 1 if @entries.any? { |entry| entry.verdict == "refuted" }
        return 2 if @entries.any?(&.cutoff?)
        0
      end

      def observed_symbols : Array(String)
        @entries.select { |entry| entry.observed == true }.map(&.symbol)
      end

      def to_json : String
        counts = summary
        String.build do |io|
          JSON.build(io) do |json|
            json.object do
              json.field "version", SCHEMA_VERSION
              json.field "summary" do
                json.object do
                  counts.each { |key, value| json.field key, value }
                end
              end
              json.field "entries" do
                json.array { @entries.each { |entry| write_entry(json, entry) } }
              end
              json.field "observed" do
                json.array { observed_symbols.each { |symbol| json.string(symbol) } }
              end
              json.field "boundary", boundary
            end
          end
        end + "\n"
      end

      def to_markdown : String
        String.build do |io|
          io << "# TARTAN audit report\n\n"
          write_summary(io)
          write_entries(io, "Proven", "proven")
          write_entries(io, "Conditional", "conditional")
          write_refuted(io)
          write_cutoffs(io)
          write_observed(io)
          io << "## What this report does not claim\n\n" << boundary << "\n"
        end
      end

      # SARIF for GitHub code scanning: one rule per diagnostic or cutoff code,
      # and a physical location from the span each finding carries.
      def to_sarif : String
        results = [] of SARIF::Result
        @entries.each do |entry|
          results << sarif_result(entry) if entry.verdict == "refuted" || entry.verdict == "cutoff"
          entry.hypotheses.each do |hypothesis|
            results << SARIF::Result.new(
              "tartan.open_premise",
              "note",
              "#{entry.symbol} assumes #{hypothesis.symbol}: #{hypothesis.contract}",
              file: entry.file,
              line: entry.line,
              column: entry.column,
              properties: {
                "symbol"    => entry.symbol,
                "premise"   => hypothesis.id,
                "contract"  => hypothesis.contract,
                "lean_prop" => hypothesis.lean_prop,
              },
            )
          end
        end
        counts = summary
        SARIF.from_results(results, {
          "schema_version" => SCHEMA_VERSION.to_s,
          "total_methods"  => counts["methods"].to_s,
          "proven"         => counts["proven"].to_s,
          "conditional"    => counts["conditional"].to_s,
          "refuted"        => counts["refuted"].to_s,
          "cutoff"         => counts["cutoff"].to_s,
        })
      end

      # What the counts do not say, in one paragraph a reader can quote.
      def boundary : String
        counts = summary
        text = String.build do |io|
          io << "Proven means Lean accepted an obligation emitted from the canonical IR against the modelled "
          io << "semantics; it is not a claim about runtime behaviour, memory safety, or the types of "
          io << "unannotated parameters. "
          if counts["conditional"].positive?
            io << "Conditional methods hold only under the open premises listed with them. "
          end
          if counts["cutoff"].positive?
            io << "#{counts["cutoff"]} method(s) were not checked and carry a reason instead of a verdict. "
          end
          unseen = @entries.count { |entry| entry.observed == false && entry.symbol != Frontends::Syntax::Frontend::FILE_SYMBOL }
          io << "#{unseen} method(s) were never observed at runtime. " if unseen.positive?
          io << "A cutoff is not a failure; it says TARTAN stopped before deciding, and it is counted apart from "
          io << "a refutation."
        end
        text.strip
      end

      private def write_entry(json : JSON::Builder, entry : Entry) : Nil
        json.object do
          write_entry_fields(json, entry)
          json.field "observed", entry.observed
          json.field "hypotheses" do
            json.array { entry.hypotheses.each { |hypothesis| write_hypothesis(json, hypothesis) } }
          end
        end
      end

      private def write_entry_fields(json : JSON::Builder, entry : Entry) : Nil
        json.field "file", entry.file
        json.field "line", entry.line
        json.field "column", entry.column
        json.field "symbol", entry.symbol
        json.field "verdict", entry.verdict
        json.field "code", entry.code
        json.field "message", entry.message
        json.field "witness", entry.witness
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

      private def sarif_result(entry : Entry) : SARIF::Result
        properties = {
          "symbol"  => entry.symbol,
          "verdict" => entry.verdict,
        }
        if witness = entry.witness
          properties["witness"] = witness
        end
        SARIF::Result.new(
          entry.code || "tartan.cutoff",
          entry.cutoff? ? "warning" : "error",
          entry.message || "#{entry.symbol} is #{entry.verdict}",
          file: entry.file,
          line: entry.line,
          column: entry.column,
          properties: properties,
        )
      end

      private def write_summary(io : IO) : Nil
        counts = summary
        io << "| Verdict | Methods |\n| --- | ---: |\n"
        %w[methods proven conditional refuted cutoff].each do |key|
          io << "| " << key << " | " << counts[key] << " |\n"
        end
        io << '\n'
      end

      private def write_entries(io : IO, title : String, verdict : String) : Nil
        selected = @entries.select { |entry| entry.verdict == verdict }
        io << "## " << title << " (" << selected.size << ")\n\n"
        if selected.empty?
          io << "None.\n\n"
          return
        end
        selected.each do |entry|
          io << "- `" << entry.location << "` `" << entry.symbol << '`'
          io << ": " << premises_text(entry) unless entry.hypotheses.empty?
          io << '\n'
          entry.hypotheses.each { |hypothesis| io << "  - `" << hypothesis.symbol << "`: " << hypothesis.contract << '\n' }
        end
        io << '\n'
      end

      private def write_refuted(io : IO) : Nil
        selected = @entries.select { |entry| entry.verdict == "refuted" }
        io << "## Refuted (" << selected.size << ")\n\n"
        if selected.empty?
          io << "None.\n\n"
          return
        end
        selected.each do |entry|
          io << "- `" << entry.location << "` `" << entry.symbol << '`'
          io << ": " << (entry.message || "the obligation is false") if entry.message
          io << " (witness `" << entry.witness << "`)" if entry.witness
          io << '\n'
        end
        io << '\n'
      end

      private def write_cutoffs(io : IO) : Nil
        selected = @entries.select(&.cutoff?)
        io << "## Cut off (" << selected.size << ")\n\n"
        if selected.empty?
          io << "None.\n\n"
          return
        end
        selected.each do |entry|
          io << "- `" << entry.location << "` `" << entry.symbol << "`: " << (entry.code || "cutoff")
          io << ": " << entry.message if entry.message
          io << '\n'
        end
        io << '\n'
      end

      private def write_observed(io : IO) : Nil
        symbols = observed_symbols
        io << "## Observed at runtime (" << symbols.size << ")\n\n"
        if symbols.empty?
          io << "No method was observed; pass `--runtime` a `tartan runtime --format json` report to fill this in.\n\n"
          return
        end
        symbols.each { |symbol| io << "- `" << symbol << "`\n" }
        io << '\n'
      end

      private def premises_text(entry : Entry) : String
        count = entry.hypotheses.size
        "#{count} open #{count == 1 ? "premise" : "premises"}"
      end
    end

    extend self

    # Builds one document from the per-file outcomes `tartan verify` already
    # produces.  A file the frontend could not read arrives as `failures` and
    # becomes one file-level cutoff, so one bad file cannot discard the rest.
    def build(
      outcomes : Array(Verify::Outcome),
      root : String = Dir.current,
      failures : Array(Tuple(String, String)) = [] of Tuple(String, String),
    ) : Document
      entries = [] of Entry
      outcomes.each do |outcome|
        outcome.entries.each { |entry| entries << entry_for(outcome.file, entry, root) }
        outcome.cutoffs.each do |cutoff|
          next if outcome.entries.any? { |entry| entry.symbol == cutoff.symbol }
          entries << cutoff_entry(cutoff, outcome.file, root)
        end
      end
      failures.each do |file, message|
        entries << Entry.new(relative(file, root), Frontends::Syntax::Frontend::FILE_SYMBOL, "cutoff",
          code: IR::CutoffReason::UnsupportedSyntax.to_token, message: message)
      end
      Document.new(entries)
    end

    # A path inside the working directory is written relative to it; anything
    # else keeps the spelling it came in with.
    def relative(path : String, root : String) : String
      prefix = root.ends_with?('/') ? root : "#{root}/"
      stripped = path.starts_with?(prefix) ? path[prefix.size..] : path
      stripped.starts_with?("./") ? stripped[2..] : stripped
    end

    private def entry_for(file : String, entry : Verify::Entry, root : String) : Entry
      report = entry.report
      diagnostic = report.diagnostics.first?
      span = entry.method.try(&.span)
      Entry.new(
        relative(span.try(&.file) || diagnostic.try(&.file) || file, root),
        entry.symbol,
        report.verdict.to_token,
        diagnostic.try(&.line) || span.try(&.start_line),
        diagnostic.try(&.column) || span.try(&.start_column),
        code: diagnostic.try(&.code),
        message: diagnostic.try(&.message),
        witness: report.diagnostics.compact_map(&.witness).first?,
        hypotheses: report.hypotheses,
        observed: report.observed,
      )
    end

    private def cutoff_entry(cutoff : IR::CutoffEvent, file : String, root : String) : Entry
      span = cutoff.span
      Entry.new(
        relative(span.try(&.file) || file, root),
        cutoff.symbol,
        "cutoff",
        span.try(&.start_line),
        span.try(&.start_column),
        code: cutoff.reason.to_token,
        message: cutoff.message,
      )
    end
  end
end
