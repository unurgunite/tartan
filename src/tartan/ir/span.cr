module Tartan
  module IR
    # A half-open source region.  Lines and columns are one-based; the end
    # position is exclusive.
    struct SourceSpan
      getter file : String
      getter start_line : Int32
      getter start_column : Int32
      getter end_line : Int32
      getter end_column : Int32

      def initialize(
        @file : String,
        @start_line : Int32,
        @start_column : Int32,
        @end_line : Int32,
        @end_column : Int32,
      )
        raise ArgumentError.new("span file must not be empty") if @file.empty?
        if @start_line < 1 || @start_column < 1 || @end_line < 1 || @end_column < 1
          raise ArgumentError.new("span positions are one-based")
        end
        if @end_line < @start_line ||
           (@end_line == @start_line && @end_column < @start_column)
          raise ArgumentError.new("span end precedes span start")
        end
      end

      # Renders as `file:line:column`, matching how diagnostics are printed.
      def to_s(io : IO) : Nil
        io << @file << ':' << @start_line << ':' << @start_column
      end
    end
  end
end
