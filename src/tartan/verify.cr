require "json"

require "./ir"
require "./contracts"
require "./certificate"
require "./diagnostics"
require "./backends/lean4/emitter"
require "./backends/lean4/batch_emitter"
require "./cache"
require "./limits"
require "./frontends"

module Tartan
  # The verification of one source file, shared by `tartan verify` and the
  # daemon.  A transport decides how the outcome is printed; it does not decide
  # what was verified, so the two cannot drift apart.
  module Verify
    extend self

    # One method and what Lean said about it.
    struct Entry
      getter symbol : String
      getter report : Diagnostics::Report
      getter method : IR::Method?

      def initialize(@symbol : String, @report : Diagnostics::Report, @method : IR::Method? = nil)
      end
    end

    # Everything one file produced: a report per method and the places the
    # frontend stopped short.
    struct Outcome
      getter file : String
      getter entries : Array(Entry)
      getter cutoffs : Array(IR::CutoffEvent)
      getter unused_declarations : Array(Contracts::Declarations::Signature)
      getter warnings : Array(String)
      getter missing_declarations : Array(Contracts::Declarations::Signature)
      getter declined_declarations : Array(Contracts::Declarations::Signature)
      getter declarations : Contracts::Declarations::Usage?

      def initialize(
        @file : String,
        @entries : Array(Entry) = [] of Entry,
        @cutoffs : Array(IR::CutoffEvent) = [] of IR::CutoffEvent,
        @unused_declarations : Array(Contracts::Declarations::Signature) = [] of Contracts::Declarations::Signature,
        @warnings : Array(String) = [] of String,
        @missing_declarations : Array(Contracts::Declarations::Signature) = [] of Contracts::Declarations::Signature,
        @declined_declarations : Array(Contracts::Declarations::Signature) = [] of Contracts::Declarations::Signature,
        @declarations : Contracts::Declarations::Usage? = nil,
      )
      end

      # The exit code the file's reports ask for.  The strict policy is the
      # caller's, because the report does not carry it.
      def exit_code : Int32
        worst = @entries.max_of?(&.report.exit_code)
        return worst if worst
        @cutoffs.empty? ? 0 : 2
      end
    end

    def file(
      path : String,
      declarations : Contracts::Declarations::Set? = nil,
      lake : String? = Process.find_executable("lake"),
      workspace : String = Diagnostics::Verifier.project_dir,
      observed : Set(String)? = nil,
    ) : Outcome
      verify_result(Frontends.translate_file(path, declarations), path, lake, workspace, observed)
    end

    def source(
      text : String,
      path : String,
      declarations : Contracts::Declarations::Set? = nil,
      lake : String? = Process.find_executable("lake"),
      workspace : String = Diagnostics::Verifier.project_dir,
      observed : Set(String)? = nil,
    ) : Outcome
      verify_result(Frontends.translate(text, path, declarations), path, lake, workspace, observed)
    end

    # A method whose obligation the emitter cannot write a proof for is a
    # refutation when the two types are disjoint and a limit otherwise.
    def method_report(
      method : IR::Method,
      lake : String?,
      workspace : String = Diagnostics::Verifier.project_dir,
    ) : Diagnostics::Report
      # A goal of Top or premises that restate the goal settle without the
      # emitter, so an unexpressible pair does not hide the cutoff reason.
      if lake && (Diagnostics::Verifier.vacuous?(method) || Diagnostics::Verifier.tautological?(method))
        return Diagnostics::Verifier.verify(method, lake, workspace)
      end
      lean = Backends::Lean4::Emitter.new.emit(method)
      return Diagnostics::Verifier.verify(method, lake, workspace, lean) if lake

      Diagnostics::Report.new(
        [Diagnostics::Diagnostic.new("tartan.toolchain_error", "error", "lake not found on PATH")],
      )
    rescue ex : Backends::Lean4::Emitter::UnsupportedSubtyping
      Certificate.refutable?(method.body.static_type, method.return_type) ? refuted_report(method, ex) : unsupported_report(method, ex)
    end

    # The obligation the emitter could not express, reported against the method
    # it belongs to so a file run continues and reaches the same verdict
    # `tartan coverage` would give that method.
    def unsupported_report(method : IR::Method, ex : Exception) : Diagnostics::Report
      diagnostic = Diagnostics::Diagnostic.new(
        "tartan.unsupported_subtyping",
        "error",
        ex.message || "unsupported subtyping",
        method.span.try(&.file),
        method.span.try(&.start_line),
        method.span.try(&.start_column),
      )
      Diagnostics::Report.new([diagnostic], method.hypotheses, Diagnostics::Verdict::Cutoff)
    end

    # A false obligation is a verdict TARTAN can state without Lean: two
    # different primitive types are disjoint in `Tartan.Subtype`.
    def refuted_report(method : IR::Method, ex : Exception) : Diagnostics::Report
      diagnostic = Diagnostics::Diagnostic.new(
        "tartan.refuted_obligation",
        "error",
        refutation_message(method, ex),
        method.span.try(&.file),
        method.span.try(&.start_line),
        method.span.try(&.start_column),
        witness: Diagnostics::Witness.describe(method),
      )
      Diagnostics::Report.new([diagnostic], method.hypotheses, Diagnostics::Verdict::Refuted)
    end

    # Two different primitive types are disjoint, so the message can name the
    # reason instead of repeating the emitter's inability to prove it.
    def refutation_message(method : IR::Method, ex : Exception) : String
      inferred = method.body.static_type.normalize.to_lean
      declared = method.return_type.normalize.to_lean
      return ex.message || "the inferred type is not below the declared type" if inferred == declared
      "#{inferred} is not below #{declared}: they are different primitive types, which are disjoint"
    end

    # A failure that stopped the whole file, as the report a transport prints.
    # The code says what kind of failure it was, so a client reads the same
    # vocabulary from the daemon and from `tartan verify --format json`.
    def failure_report(ex : Exception) : Diagnostics::Report
      case ex
      when Backends::Lean4::Emitter::UnsupportedSubtyping
        Diagnostics::Report.new([Diagnostics::Diagnostic.new("tartan.unsupported_subtyping", "error", ex.message || "unsupported subtyping")])
      when JSON::ParseException, ArgumentError
        Diagnostics::Report.new([Diagnostics::Diagnostic.new("tartan.parse_error", "error", ex.message || "invalid method payload")])
      when IO::Error
        Diagnostics::Report.new([Diagnostics::Diagnostic.new("tartan.io_error", "error", ex.message || "input/output error")])
      else
        Diagnostics::Report.new([Diagnostics::Diagnostic.new("tartan.internal_error", "error", ex.message || ex.class.name)])
      end
    end

    private def verify_result(
      result : Frontends::Syntax::Result,
      file : String,
      lake : String?,
      workspace : String,
      observed : Set(String)? = nil,
    ) : Outcome
      usage = result.declaration_usage
      batched = batch_reports(result.methods, lake, workspace)
      entries = result.methods.map do |method|
        report = (batched[method.symbol]? || method_report(method, lake, workspace))
          .with_assumptions(Diagnostics::Verifier.assumptions_for(method))
        report = report.with_declarations(usage) if usage
        report = report.with_observed(observed.includes?(method.symbol)) if observed
        Entry.new(method.symbol, report, method)
      end
      add_declaration_entry(entries, result.missing_declarations, usage, file)
      Outcome.new(
        file, entries, result.cutoffs + result.file_cutoffs, result.unused_declarations, result.warnings,
        result.missing_declarations, result.declined_declarations, usage,
      )
    end

    # Proves every eligible method of a file in batched `lake env lean` runs.
    # The per-method reports this returns are the same proven/conditional
    # reports the single-method path produces.  A method whose goal is Top is
    # settled as a cutoff; a method whose premises restate its goal joins the
    # batch when the emitter can express it and still settles as a cutoff.
    # Oversized methods, ones the emitter cannot express and methods whose
    # batch Lean rejects stay out and are verified one by one.
    private def batch_reports(
      methods : Array(IR::Method),
      lake : String?,
      workspace : String,
    ) : Hash(String, Diagnostics::Report)
      reports = {} of String => Diagnostics::Report
      return reports unless lake && Diagnostics::Verifier.project?(workspace)

      settle_vacuous(methods, lake, workspace, reports)
      candidates = methods.reject { |method| batch_skipped?(method) }
      remaining = [] of IR::Method
      cached_reports(candidates, lake, workspace, reports, remaining)
      emittable = remaining.select { |method| emittable?(method) }
      accepted = Diagnostics::BatchRunner.accepted(emittable, lake, workspace)
      emittable.each_with_index do |method, index|
        reports[method.symbol] = batch_report(method, accepted[index], lake, workspace)
      end
      reports
    end

    private def settle_vacuous(
      methods : Array(IR::Method),
      lake : String,
      workspace : String,
      reports : Hash(String, Diagnostics::Report),
    ) : Nil
      methods.each do |method|
        reports[method.symbol] = Diagnostics::Verifier.verify(method, lake, workspace) if Diagnostics::Verifier.vacuous?(method)
      end
    end

    private def batch_report(method : IR::Method, accepted : Bool, lake : String, workspace : String) : Diagnostics::Report
      return method_report(method, lake, workspace) unless accepted
      return Diagnostics::Verifier.verify(method, lake, workspace) if Diagnostics::Verifier.tautological?(method)

      store_batch_report(method, lake, workspace)
    end

    private def cached_reports(
      candidates : Array(IR::Method),
      lake : String,
      workspace : String,
      reports : Hash(String, Diagnostics::Report),
      remaining : Array(IR::Method),
    ) : Nil
      candidates.each do |method|
        cached = cache_hit(method, lake, workspace)
        if cached
          reports[method.symbol] = cached
        else
          remaining << method
        end
      end
    end

    private def store_batch_report(method : IR::Method, lake : String, workspace : String) : Diagnostics::Report
      report = Diagnostics::Report.new([] of Diagnostics::Diagnostic, method.hypotheses)
      Cache.store(Cache.key(method, workspace, lake), report, workspace) if Cache.enabled?
      report
    end

    private def batch_skipped?(method : IR::Method) : Bool
      Diagnostics::Verifier.vacuous?(method) || oversized?(method)
    end

    private def cache_hit(method : IR::Method, lake : String, workspace : String) : Diagnostics::Report?
      return unless Cache.enabled?
      Cache.fetch(Cache.key(method, workspace, lake))
    end

    private def oversized?(method : IR::Method) : Bool
      limit = Limits.max_ir_nodes
      !limit.nil? && IR::Size.method_nodes(method) > limit
    end

    private def emittable?(method : IR::Method) : Bool
      Backends::Lean4::Emitter.new.emit(method)
      true
    rescue Backends::Lean4::Emitter::UnsupportedSubtyping
      false
    end

    # A declaration for a method the file's own class does not define is a
    # warning about this file, not a verdict on any one method.  It rides in a
    # `<file>` report, and only appears when such a declaration exists (or
    # when an empty file has declarations to report at all).
    private def add_declaration_entry(
      entries : Array(Entry),
      missing : Array(Contracts::Declarations::Signature),
      usage : Contracts::Declarations::Usage?,
      file : String,
    ) : Nil
      return unless usage
      diagnostics = missing.map { |signature| declaration_diagnostic(signature.symbol, file) }
      return if diagnostics.empty? && (!entries.empty? || usage.unused.zero? && usage.declined.empty?)
      entries << Entry.new(
        Frontends::Syntax::Frontend::FILE_SYMBOL,
        Diagnostics::Report.new(diagnostics, verdict: Diagnostics::Verdict::Proven, declarations: usage),
      )
    end

    private def declaration_diagnostic(symbol : String, file : String) : Diagnostics::Diagnostic
      Diagnostics::Diagnostic.new(
        "tartan.declaration_missing", "warning",
        "declaration for #{symbol} has no method in #{file}", file,
      )
    end
  end
end
