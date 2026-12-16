require "../../ir"

module Tartan
  module Frontends
    module Syntax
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
      # This is a frontend bug, not a legitimate cutoff: it is reported as a
      # cutoff for the method it happened in, naming the method, so one such
      # failure cannot take the rest of the file or the coverage run with it.
      class InternalError < Exception
        # The closed cutoff reason set has no member for a translator bug, so
        # the event keeps the generic reason and its message spells the bug out.
        REASON = IR::CutoffReason::UnsupportedSyntax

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
