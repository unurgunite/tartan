module Tartan
  module Diagnostics
    # One Lean compiler message.  Continuation lines carry the goal context and
    # any source excerpt Lean prints below the header.
    struct LeanMessage
      getter file : String?
      getter line : Int32?
      getter column : Int32?
      getter severity : String
      getter message : String
      getter detail : String

      def initialize(
        @file : String?,
        @line : Int32?,
        @column : Int32?,
        @severity : String,
        @message : String,
        @detail : String,
      )
      end

      def code : String
        text = "#{@message}\n#{@detail}"
        return "lean.unsolved_goals" if text.includes?("unsolved goals")
        return "lean.timeout" if text.includes?("maximum heartbeats") || text.includes?("timeout")
        return "lean.type_mismatch" if text.includes?("Type mismatch")
        return "lean.tactic_error" if text.includes?("Tactic") || text.includes?("tactic")
        return "lean.warning" if @severity == "warning"
        "lean.error"
      end

      def goal : String?
        return unless @detail.includes?("⊢")
        @detail
      end

      # Two messages belong to the same Lean position and carry the same text.
      def same_header?(other : LeanMessage) : Bool
        @file == other.file && @line == other.line && @column == other.column && same_text?(other)
      end

      # Two messages of the same severity say the same thing, wherever Lean put them.
      def same_text?(other : LeanMessage) : Bool
        @severity == other.severity && @message == other.message
      end
    end

    # Parses the diagnostic block format printed by `lake env lean`.
    module LeanOutput
      extend self

      HEADER = /^(?<file>.+?):(?<line>\d+):(?<column>\d+): (?<severity>error|warning|info): (?<message>.*)$/
      BARE   = /^(?<severity>error|warning|info): (?<message>.*)$/
      # Lean prints code excerpts under some errors, prefixed with source markers.
      SOURCE_EXCERPT = /^\s*(\d+\s*)?│/

      def parse(raw : String) : Array(LeanMessage)
        messages = [] of LeanMessage
        current : MessageBuilder? = nil
        raw.each_line do |line|
          if match = HEADER.match(line)
            messages << current.build if current
            current = start_message(match)
          elsif match = BARE.match(line)
            messages << current.build if current
            current = MessageBuilder.new(match["severity"], match["message"])
          elsif current
            current.detail << line unless SOURCE_EXCERPT.matches?(line)
          end
        end
        messages << current.build if current
        messages
      end

      private def start_message(match : Regex::MatchData) : MessageBuilder
        MessageBuilder.new(
          match["severity"],
          match["message"],
          match["file"],
          match["line"].to_i,
          match["column"].to_i,
        )
      end

      private class MessageBuilder
        getter detail = [] of String

        def initialize(
          @severity : String,
          @message : String,
          @file : String? = nil,
          @line : Int32? = nil,
          @column : Int32? = nil,
        )
        end

        def build : LeanMessage
          LeanMessage.new(@file, @line, @column, @severity, @message, detail.join("\n").strip)
        end
      end
    end
  end
end
