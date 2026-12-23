module Tartan
  module Diagnostics
    # One premise a method's verdict rests on, with where it came from.
    struct Assumption
      getter source : String
      getter reference : String

      def initialize(@source : String, @reference : String)
        raise ArgumentError.new("assumption source must not be empty") if @source.empty?
        raise ArgumentError.new("assumption reference must not be empty") if @reference.empty?
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "source", @source
          json.field "reference", @reference
        end
      end
    end
  end
end
