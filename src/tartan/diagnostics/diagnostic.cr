require "json"

module Tartan
  module Diagnostics
    # A single verification finding.  The JSON shape is part of the public
    # diagnostics schema documented in DIAGNOSTICS.md.
    struct Diagnostic
      getter code : String
      getter severity : String
      getter message : String
      getter file : String?
      getter line : Int32?
      getter column : Int32?
      getter goal : String?
      getter trace : Array(String)
      getter witness : String?

      def initialize(
        @code : String,
        @severity : String,
        @message : String,
        @file : String? = nil,
        @line : Int32? = nil,
        @column : Int32? = nil,
        @goal : String? = nil,
        @trace : Array(String) = [] of String,
        @witness : String? = nil,
      )
      end

      def with_witness(value : String?) : Diagnostic
        return self unless value
        Diagnostic.new(@code, @severity, @message, @file, @line, @column, @goal, @trace, value)
      end

      def error? : Bool
        @severity == "error"
      end

      def location : String?
        return unless file = @file
        "#{file}:#{@line || 1}:#{@column || 1}"
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "code", @code
          json.field "severity", @severity
          json.field "message", @message
          json.field "file", @file
          json.field "line", @line
          json.field "column", @column
          json.field "goal", @goal
          json.field "trace" do
            json.array do
              @trace.each { |line| json.string(line) }
            end
          end
          json.field "witness", @witness
        end
      end
    end
  end
end
