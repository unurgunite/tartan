require "../ir"
require "./diagnostic"
require "./lean_output"
require "./lean_runner"
require "./reporter"
require "../backends/lean4/emitter"
require "./report"

module Tartan
  module Diagnostics
    # Proves one IR method by emitting Lean, compiling it and parsing the
    # result.  The CLI and the corpus runner share this so both see the same
    # verdict for the same method.
    module Verifier
      extend self

      # A report together with the raw compiler result, for callers that need
      # more than the verdict (the certificate bundle records axioms).
      struct Outcome
        getter report : Report
        getter result : LeanResult

        def initialize(@report : Report, @result : LeanResult)
        end
      end

      # Emits the method, runs `lake env lean`, and returns the report.
      def verify(
        method : IR::Method,
        lake : String,
        workspace : String = project_dir,
        lean : String? = nil,
        timeout : Time::Span? = nil,
      ) : Report
        verify_detailed(method, lake, workspace, lean, timeout: timeout).report
      end

      # A goal of `Top` is satisfied by every type, so a proof of it says
      # nothing about the method.  Counting it as proven would inflate every
      # coverage number, so it is a cutoff and Lean is not started at all.
      def vacuous?(method : IR::Method) : Bool
        method.return_type.normalize.is_a?(IR::Type::Top)
      end

      # The same run, with the compiler output kept.  `probe` is appended after
      # the module, which is how the certificate learns the axiom list.
      def verify_detailed(
        method : IR::Method,
        lake : String,
        workspace : String = project_dir,
        lean : String? = nil,
        probe : String = "",
        timeout : Time::Span? = nil,
      ) : Outcome
        return Outcome.new(vacuous_report(method), LeanResult.new("", "the goal is Top", false, 2)) if vacuous?(method)
        lean ||= Backends::Lean4::Emitter.new.emit(method)
        hypotheses = method.hypotheses
        File.tempfile("tartan-verify", ".lean") do |file|
          file.print lean
          file.print probe
          file.flush
          result = LeanRunner.run(lake, file.path, workspace, timeout)
          return Outcome.new(report_for(result, method, file.path, hypotheses), result)
        end
        raise IO::Error.new("could not write a temporary Lean module")
      end

      private def report_for(
        result : LeanResult,
        method : IR::Method,
        path : String,
        hypotheses : Array(IR::Hypothesis),
      ) : Report
        return Report.new([] of Diagnostic, hypotheses) if result.success?
        diagnostics = Reporter.diagnostics_for(result, method, path)
        return Report.new(diagnostics, hypotheses) if IR::Type.refutable?(method.body.static_type, method.return_type)
        # A module TARTAN believed correct was rejected: the emitter, a premise
        # or the toolchain fell short, which is a limit and not a counterexample.
        Report.new([limitation(diagnostics)] + diagnostics, hypotheses)
      end

      private def vacuous_report(method : IR::Method) : Report
        span = method.span
        diagnostic = Diagnostic.new(
          "tartan.vacuous_goal",
          "error",
          "the goal is Top, so nothing was proved about #{method.symbol}",
          span.try(&.file),
          span.try(&.start_line),
          span.try(&.start_column),
        )
        Report.new([diagnostic], method.hypotheses)
      end

      # The verdict for a rejection of a module that was supposed to hold.
      private def limitation(diagnostics : Array(Diagnostic)) : Diagnostic
        first = diagnostics.first?
        Diagnostic.new(
          "tartan.search_limit_exceeded",
          "error",
          first ? "Lean rejected a module TARTAN expected to hold: #{first.message}" : "Lean rejected a module TARTAN expected to hold",
          first.try(&.file),
          first.try(&.line),
          first.try(&.column),
        )
      end

      # The directory holding the Lean workspace, so `lake env lean` resolves
      # the Tartan library.
      def project_dir : String
        return "." if File.exists?("lakefile.lean") || File.exists?("lakefile.toml")
        return "lean" if File.exists?(File.join("lean", "lakefile.lean"))
        "."
      end
    end
  end
end
