require "compiler/crystal/syntax"

module Tartan
  module Frontends
    module Crystal
      # Raised when the frontend meets a construct it cannot translate soundly.
      #
      # A cutoff is not a refutation: the CLI reports it and exits with the
      # execution-error code, because the obligation was never checked.
      class Unsupported < Exception
        getter span : IR::SourceSpan?
        getter reason : String

        def initialize(@reason : String, @span : IR::SourceSpan? = nil)
          super(@span ? "#{@reason} at #{@span}" : @reason)
        end
      end

      # Raised when the Crystal parser rejects the source file.
      class ParseError < Exception
      end
    end
  end
end
