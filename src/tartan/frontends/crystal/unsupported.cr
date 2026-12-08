require "../../ir"

module Tartan
  module Frontends
    module Crystal
      # Raised when the frontend meets a construct it cannot translate soundly.
      #
      # A cutoff is not a refutation: the CLI reports it and exits with the
      # execution-error code, because the obligation was never checked.  The
      # reason is a member of the closed `IR::CutoffReason` set so coverage
      # numbers stay comparable between releases.
      class Unsupported < Exception
        getter reason : IR::CutoffReason
        getter detail : String
        getter span : IR::SourceSpan?

        def initialize(@reason : IR::CutoffReason, @detail : String, @span : IR::SourceSpan? = nil)
          super(@span ? "#{@detail} at #{@span}" : @detail)
        end
      end

      # Raised when the frontend contradicts itself on the supported subset.
      #
      # This is a frontend bug, not a legitimate cutoff: the CLI reports it as
      # an internal error and exits with the execution-error code.
      class InternalError < Exception
        getter detail : String
        getter span : IR::SourceSpan?

        def initialize(@detail : String, @span : IR::SourceSpan? = nil)
          super(@span ? "#{@detail} at #{@span}" : @detail)
        end
      end

      # Raised when the Crystal parser rejects the source file.
      class ParseError < Exception
      end
    end
  end
end
