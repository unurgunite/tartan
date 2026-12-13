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
        # Lean never looked at the module: a missing olean, a lake that failed to
        # load, a file the toolchain could not find.  That is not a message about
        # the method, so it does not get a message code about the method.
        return [generic(result, method, generated_path)] if toolchain_failure?(result.combined)
        messages = merge_duplicates(LeanOutput.parse(result.combined))
        return [generic(result, method, generated_path)] if messages.empty?
        return messages.map { |message| from_lean(message, method, generated_path) } unless method.span
        collapse_to_span(messages, method, generated_path)
      end

      # Without a source map every generated position lands on the same span, so
      # two errors of the same kind read as one message repeated. Fold one error
      # per distinct message text, keep every goal block, and leave the warnings
      # alone.
      private def collapse_to_span(messages : Array(LeanMessage), method : IR::Method, generated_path : String) : Array(Diagnostic)
        folds = [] of Array(LeanMessage)
        messages.each do |message|
          fold = message.severity == "error" ? folds.find(&.first.same_text?(message)) : nil
          fold ? fold << message : folds << [message]
        end
        folds.map { |fold| from_lean(fold_messages(fold), method, generated_path) }
      end

      # Lean prints one header per position, so a tactic that fails on several
      # goals repeats the same message at the same position. Fold those into one
      # diagnostic with one goal block per offending goal.
      private def merge_duplicates(messages : Array(LeanMessage)) : Array(LeanMessage)
        groups = [] of Array(LeanMessage)
        messages.each do |message|
          group = groups.find(&.first.same_header?(message))
          group ? group << message : groups << [message]
        end
        groups.map { |group| fold_messages(group) }
      end

      # One message carrying the goal block of every folded message. Warnings keep
      # their own text, so a fold of warnings would invent a shared goal.
      private def fold_messages(group : Array(LeanMessage)) : LeanMessage
        first = group.first
        goals = group.compact_map(&.goal)
        goals.uniq!
        LeanMessage.new(
          first.file,
          first.line,
          first.column,
          first.severity,
          first.message,
          goals.join("\n\n"),
        )
      end

      private def from_lean(message : LeanMessage, method : IR::Method, generated_path : String) : Diagnostic
        file, line, column = mapped_location(message, method, generated_path)
        trace = message.goal ? Tracer.trace(method.body) : [] of String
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
