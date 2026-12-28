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
        getter symbols : RbsSymbols

        def initialize(@path : String, @symbols : RbsSymbols = RbsSymbols.new)
          @signatures = [] of Declarations::Signature
          @diagnostics = [] of Diagnostic
          @by_symbol = {} of String => Declarations::Signature
        end

        def add_signature(signature : Declarations::Signature, line : Int32 = 1) : Nil
          existing = @by_symbol[signature.symbol]?
          if existing
            return if existing.canonical_json == signature.canonical_json
            add_diagnostic(line, "conflicting declaration for #{signature.symbol}")
            return
          end
          @by_symbol[signature.symbol] = signature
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
