require "json"

require "./ir"
require "./contracts"
require "./certificate"
require "./diagnostics"
require "./backends/lean4/emitter"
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

      def initialize(@symbol : String, @report : Diagnostics::Report)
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

      def initialize(
        @file : String,
        @entries : Array(Entry) = [] of Entry,
        @cutoffs : Array(IR::CutoffEvent) = [] of IR::CutoffEvent,
        @unused_declarations : Array(Contracts::Declarations::Signature) = [] of Contracts::Declarations::Signature,
        @warnings : Array(String) = [] of String,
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
    ) : Outcome
      verify_result(Frontends.translate_file(path, declarations), path, lake, workspace)
    end

    def source(
      text : String,
      path : String,
      declarations : Contracts::Declarations::Set? = nil,
      lake : String? = Process.find_executable("lake"),
      workspace : String = Diagnostics::Verifier.project_dir,
    ) : Outcome
      verify_result(Frontends.translate(text, path, declarations), path, lake, workspace)
    end

    # A method whose obligation the emitter cannot write a proof for is a
    # refutation when the two types are disjoint and a limit otherwise.
    def method_report(
      method : IR::Method,
      lake : String?,
      workspace : String = Diagnostics::Verifier.project_dir,
    ) : Diagnostics::Report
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
    ) : Outcome
      entries = result.methods.map do |method|
        Entry.new(method.symbol, method_report(method, lake, workspace))
      end
      Outcome.new(file, entries, result.cutoffs + result.file_cutoffs, result.unused_declarations, result.warnings)
    end
  end
end
