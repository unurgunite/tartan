module Tartan
  module IR
    # One premise a method's verdict rests on, with where it came from.
    #
    # External gem signatures also carry their provenance and trust status so a
    # report can show the exact claim a proof relied on.
    struct Assumption
      getter source : String
      getter reference : String
      getter gem : String?
      getter version : String?
      getter file : String?
      getter digest : String?
      getter status : String?

      def initialize(
        @source : String,
        @reference : String,
        @gem : String? = nil,
        @version : String? = nil,
        @file : String? = nil,
        @digest : String? = nil,
        @status : String? = nil,
      )
        raise ArgumentError.new("assumption source must not be empty") if @source.empty?
        raise ArgumentError.new("assumption reference must not be empty") if @reference.empty?
      end

      def external? : Bool
        @source == "external_signature"
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "source", @source
          json.field "reference", @reference
          json.field "gem", @gem if @gem
          json.field "version", @version if @version
          json.field "file", @file if @file
          json.field "digest", @digest if @digest
          json.field "status", @status if @status
        end
      end
    end
  end
end
