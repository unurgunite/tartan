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

      # Emits the method, runs `lake env lean`, and returns the report.
      def verify(
        method : IR::Method,
        lake : String,
        workspace : String = project_dir,
        lean : String? = nil,
      ) : Report
        lean ||= Backends::Lean4::Emitter.new.emit(method)
        File.tempfile("tartan-verify", ".lean") do |file|
          file.print lean
          file.flush
          result = LeanRunner.run(lake, file.path, workspace)
          hypotheses = method.hypotheses
          return Report.new([] of Diagnostic, hypotheses) if result.success?
          return Report.new(Reporter.diagnostics_for(result, method, file.path), hypotheses)
        end
        Report.new([] of Diagnostic)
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
