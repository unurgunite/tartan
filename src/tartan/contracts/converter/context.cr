module Tartan
  module Contracts
    module Converter
      # One source construct that could not be converted.  The line points at
      # the declaration in the input file and the message names the construct.
      record Diagnostic, file : String, line : Int32, message : String do
        def to_s(io : IO) : Nil
          io << file << ':' << line << ": " << message
        end
      end

      # Shared state while one file is converted.
      class Context
        getter path : String
        getter signatures : Array(Declarations::Signature)
        getter diagnostics : Array(Diagnostic)

        def initialize(@path : String)
          @signatures = [] of Declarations::Signature
          @diagnostics = [] of Diagnostic
        end

        def add_signature(signature : Declarations::Signature) : Nil
          @signatures << signature
        end

        def add_diagnostic(line : Int32, message : String) : Nil
          @diagnostics << Diagnostic.new(@path, line, message)
        end
      end

      # Raised while parsing one declaration; the caller turns it into a
      # diagnostic so one unsupported line does not abort the whole file.
      class Unsupported < Exception
      end
    end
  end
end
