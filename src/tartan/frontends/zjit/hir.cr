require "json"

module Tartan
  module Frontends
    # Reads ZJIT's textual HIR dump into a small model and checks the declared
    # types against the transfer rules of a narrow instruction subset.
    module ZJIT
      # Raised when a dump cannot be read or does not look like `--zjit-dump-hir`.
      class ParseError < Exception
      end

      # A virtual register and its declared HIR type, used for block parameters.
      struct ValueRef
        getter name : String
        getter type : String

        def initialize(@name : String, @type : String)
        end
      end

      # One line of HIR: an optional result id and declared type, an opcode and
      # its top-level operands.
      struct Instruction
        getter id : String?
        getter declared_type : String?
        getter opcode : String
        getter operands : Array(String)
        getter line : Int32
        getter text : String

        def initialize(
          @id : String?,
          @declared_type : String?,
          @opcode : String,
          @operands : Array(String),
          @line : Int32,
          @text : String,
        )
        end
      end

      # A basic block with its parameters and instructions.
      class Block
        getter id : String
        getter params : Array(ValueRef)
        getter instructions : Array(Instruction)

        def initialize(@id : String, @params : Array(ValueRef) = [] of ValueRef)
          @instructions = [] of Instruction
        end
      end

      # One dumped function, carrying the source location from its header.
      class Function
        getter name : String
        getter file : String
        getter source_line : Int32
        getter blocks : Array(Block)

        def initialize(@name : String, @file : String, @source_line : Int32)
          @blocks = [] of Block
        end

        def instructions : Array(Instruction)
          @blocks.flat_map(&.instructions)
        end

        def block_params : Array(ValueRef)
          @blocks.flat_map(&.params)
        end
      end

      # A possible mismatch between a dump's declared type and the modelled
      # ZJIT transfer rules. It is a candidate for triage, not a verdict.
      struct Candidate
        getter function : String
        getter file : String
        getter source_line : Int32
        getter dump_line : Int32
        getter opcode : String
        getter message : String
        getter repro : String

        def initialize(
          @function : String,
          @file : String,
          @source_line : Int32,
          @dump_line : Int32,
          @opcode : String,
          @message : String,
          @repro : String,
        )
        end

        def to_json(json : JSON::Builder) : Nil
          json.object do
            json.field "function", function
            json.field "file", file
            json.field "line", source_line
            json.field "dump_line", dump_line
            json.field "opcode", opcode
            json.field "message", message
            json.field "repro", repro
          end
        end
      end

      # Parsed functions and the type-checking candidates found in them.
      class Report
        getter functions : Array(Function)
        getter candidates : Array(Candidate)

        def initialize(@functions : Array(Function), @candidates : Array(Candidate))
        end

        def candidates? : Bool
          !@candidates.empty?
        end
      end
    end
  end
end
