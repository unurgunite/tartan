require "json"

require "./cutoff_reason"
require "./span"

module Tartan
  module IR
    # One place where a frontend stopped short.
    #
    # A cutoff belongs to exactly one method (`symbol` is the method name) or to
    # the whole file when the construct sits outside any method (`symbol` is the
    # file path).  It records one reason: the cause, not the symptom.
    struct CutoffEvent
      getter reason : CutoffReason
      getter symbol : String
      getter message : String
      getter span : SourceSpan?

      def initialize(
        @reason : CutoffReason,
        @symbol : String,
        @message : String,
        @span : SourceSpan? = nil,
      )
        raise ArgumentError.new("cutoff symbol must not be empty") if @symbol.empty?
        raise ArgumentError.new("cutoff message must not be empty") if @message.empty?
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "reason", @reason.to_token
          json.field "symbol", @symbol
          json.field "message", @message
          json.field "span" do
            write_span(json)
          end
        end
      end

      def to_s(io : IO) : Nil
        io << @reason.to_token << ": " << @symbol << ": " << @message
        io << " at " << @span if @span
      end

      private def write_span(json : JSON::Builder) : Nil
        span = @span
        return json.null unless span
        json.object do
          json.field "file", span.file
          json.field "start_line", span.start_line
          json.field "start_column", span.start_column
          json.field "end_line", span.end_line
          json.field "end_column", span.end_column
        end
      end
    end
  end
end
