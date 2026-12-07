require "../ir"
require "./diagnostic"
require "./lean_output"
require "./lean_runner"
require "./tracer"

module Tartan
  module Diagnostics
    # Converts Lean compiler messages into diagnostics and maps generated Lean
    # positions back to the source span carried by the IR method.
    module Reporter
      extend self

      def diagnostics_for(result : LeanResult, method : IR::Method, generated_path : String) : Array(Diagnostic)
        messages = LeanOutput.parse(result.combined)
        return [generic(result, method, generated_path)] if messages.empty?
        messages.map { |message| from_lean(message, method, generated_path) }
      end

      private def from_lean(message : LeanMessage, method : IR::Method, generated_path : String) : Diagnostic
        file, line, column = mapped_location(message, method, generated_path)
        trace = message.severity == "error" ? Tracer.trace(method.body) : [] of String
        Diagnostic.new(message.code, message.severity, message.message, file, line, column, message.goal, trace)
      end

      private def mapped_location(message : LeanMessage, method : IR::Method, generated_path : String) : {String?, Int32?, Int32?}
        file = message.file
        line = message.line
        column = message.column
        if span = method.span
          if file == generated_path || !source_file?(file)
            file = span.file
            line = span.start_line
            column = span.start_column
          end
        end
        {file, line, column}
      end

      private def source_file?(file : String?) : Bool
        return false unless file
        file.ends_with?(".cr") || file.ends_with?(".rb")
      end

      private def generic(result : LeanResult, method : IR::Method, generated_path : String) : Diagnostic
        code = toolchain_failure?(result.combined) ? "tartan.toolchain_error" : "lean.error"
        file, line, column = method.span.try do |span|
          {span.file, span.start_line, span.start_column}
        end || {generated_path, nil, nil}
        trace = code.starts_with?("lean.") ? Tracer.trace(method.body) : [] of String
        message = result.combined.empty? ? "Lean failed without output" : result.combined
        Diagnostic.new(code, "error", message, file, line, column, nil, trace)
      end

      private def toolchain_failure?(text : String) : Bool
        text.includes?("unknown module") ||
          text.includes?("object file") ||
          text.includes?("no such file") ||
          text.includes?("failed to load")
      end
    end
  end
end
