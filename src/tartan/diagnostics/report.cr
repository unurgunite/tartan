require "json"
require "./diagnostic"

module Tartan
  module Diagnostics
    # The versioned diagnostics report printed by `tartan verify`.
    class Report
      SCHEMA_VERSION = 1

      getter diagnostics : Array(Diagnostic)

      def initialize(@diagnostics : Array(Diagnostic) = [] of Diagnostic)
      end

      def error? : Bool
        @diagnostics.any?(&.error?)
      end

      def exit_code : Int32
        return 0 unless error?
        return 2 if @diagnostics.any?(&.code.starts_with?("tartan."))
        1
      end

      def to_json : String
        String.build do |io|
          JSON.build(io) do |json|
            json.object do
              json.field "version", SCHEMA_VERSION
              json.field "diagnostics" do
                json.array do
                  @diagnostics.each(&.to_json(json))
                end
              end
            end
          end
        end
      end

      def to_text : String
        return "No diagnostics.\n" if @diagnostics.empty?
        String.build do |io|
          @diagnostics.each { |diagnostic| write_text(io, diagnostic) }
        end
      end

      private def write_text(io : IO, diagnostic : Diagnostic) : Nil
        if location = diagnostic.location
          io << location << ": "
        end
        io << diagnostic.severity << " [" << diagnostic.code << "] " << diagnostic.message << '\n'
        write_goal(io, diagnostic.goal)
        write_trace(io, diagnostic.trace)
      end

      private def write_goal(io : IO, goal : String?) : Nil
        return unless goal
        goal.each_line { |line| io << "  " << line << '\n' }
      end

      private def write_trace(io : IO, trace : Array(String)) : Nil
        return if trace.empty?
        io << "  trace:\n"
        trace.each { |line| io << "    " << line << '\n' }
      end
    end
  end
end
