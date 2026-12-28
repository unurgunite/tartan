require "../ir"
require "./zjit/hir"
require "./zjit/parser"

module Tartan
  module Frontends
    # The ZJIT HIR audit.
    #
    # The parser reads the text dump produced by Ruby's `--zjit-dump-hir`.
    # The audit compares the types printed in that dump with the transfer
    # rules of a small straight-line HIR subset. A mismatch is a candidate for
    # triage with its source location and a repro command, never a proof.
    module ZJIT
      extend self

      FIXNUM_OPS = %w[
        FixnumAdd FixnumSub FixnumMult FixnumDiv FixnumMod
        FixnumGt FixnumGe FixnumLt FixnumLe FixnumEq FixnumNeq
        FixnumAnd FixnumOr FixnumXor FixnumLShift FixnumRShift
      ]

      BOOL_OPS = %w[FixnumGt FixnumGe FixnumLt FixnumLe FixnumEq FixnumNeq]

      STRING_OPS = %w[StringCopy StringConcat StringAppend StringAppendCodepoint]

      # Audit a dump file on disk.
      def audit_file(path : String) : Report
        report_from(Parser.parse_file(path))
      end

      # Audit a dump held in memory.
      def audit_dump(source : String, path : String = "<hir>") : Report
        report_from(Parser.parse(source, path))
      end

      private def report_from(functions : Array(Function)) : Report
        candidates = [] of Candidate
        functions.each { |function| check_function(function, candidates) }
        Report.new(functions, candidates)
      end

      private def check_function(function : Function, candidates : Array(Candidate)) : Nil
        types = declared_types(function)
        function.instructions.each do |instruction|
          check_result(function, instruction, candidates)
          check_operands(function, instruction, types, candidates)
        end
      end

      private def declared_types(function : Function) : Hash(String, String)
        types = {} of String => String
        function.block_params.each { |param| types[param.name] = param.type }
        function.instructions.each do |instruction|
          id = instruction.id
          type = instruction.declared_type
          types[id] = type if id && type
        end
        types
      end

      private def check_result(
        function : Function,
        instruction : Instruction,
        candidates : Array(Candidate),
      ) : Nil
        id = instruction.id
        declared = instruction.declared_type
        expected = result_type(instruction)
        return unless id && declared && expected
        return if subtype?(declared, expected)
        add_candidate(function, instruction, candidates,
          "#{id} is declared #{declared}, but #{instruction.opcode} yields #{expected}")
      end

      private def check_operands(
        function : Function,
        instruction : Instruction,
        types : Hash(String, String),
        candidates : Array(Candidate),
      ) : Nil
        instruction.operands.each_with_index do |operand, index|
          expected = operand_type(instruction.opcode, index)
          next unless expected
          actual = types[operand]?
          next unless actual
          next if subtype?(actual, expected)
          add_candidate(function, instruction, candidates,
            "operand #{operand} of #{instruction.opcode} has type #{actual}, expected #{expected}")
        end
      end

      private def add_candidate(
        function : Function,
        instruction : Instruction,
        candidates : Array(Candidate),
        message : String,
      ) : Nil
        candidates << Candidate.new(
          function.name,
          function.file,
          function.source_line,
          instruction.line,
          instruction.opcode,
          message,
          repro_for(function),
        )
      end

      private def repro_for(function : Function) : String
        if function.file == "-e" || function.file.starts_with?("<")
          "ruby --zjit --zjit-call-threshold=5 --zjit-dump-hir -e '<script>'"
        else
          "ruby --zjit --zjit-call-threshold=5 --zjit-dump-hir #{function.file}"
        end
      end

      private def result_type(instruction : Instruction) : String?
        opcode = instruction.opcode
        return instruction.operands[1]? if opcode == "GuardType"
        return "Fixnum" if FIXNUM_OPS.includes?(opcode) && !BOOL_OPS.includes?(opcode)
        return "BoolExact" if BOOL_OPS.includes?(opcode)
        return "CBool" if opcode == "Test"
        return "StringExact" if STRING_OPS.includes?(opcode)
        return "Fixnum" if opcode == "StringGetbyte" || opcode == "StringSetbyteFixnum"
        nil
      end

      private def operand_type(opcode : String, index : Int32) : String?
        return unless index < 2
        return "Fixnum" if FIXNUM_OPS.includes?(opcode)
        return "StringExact" if opcode == "StringCopy" || opcode == "StringAppend" ||
                                opcode == "StringAppendCodepoint" || opcode == "StringGetbyte"
        return "String" if opcode == "StringConcat"
        nil
      end

      private def subtype?(declared : String, expected : String) : Bool
        declared_atoms = type_atoms(declared)
        return false if declared_atoms.empty?
        expected_atoms = type_atoms(expected)
        declared_atoms.all? { |atom| atom_covered?(atom, expected_atoms) }
      end

      private def atom_covered?(atom : String, expected : Array(String)) : Bool
        expected.includes?(atom) || (atom == "StringExact" && expected.includes?("String"))
      end

      private def type_atoms(text : String) : Array(String)
        text.split('|').flat_map do |member|
          base = member.strip.split('[', 2).first.strip
          next [] of String if base.empty?
          expand_atom(base)
        end
      end

      private def expand_atom(atom : String) : Array(String)
        case atom
        when "BoolExact" then ["TrueClass", "FalseClass"]
        when "Integer"   then ["Fixnum", "Bignum"]
        else                  [atom]
        end
      end
    end
  end
end
