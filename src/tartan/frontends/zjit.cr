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

      # Opcodes whose result type is fixed by ZJIT's type inference
      # (zjit/src/hir.rs `infer_type`), independent of operand types.
      FIXED_RESULT_TYPES = {
        "NewArray"               => "ArrayExact",
        "ArrayDup"               => "ArrayExact",
        "ToArray"                => "ArrayExact",
        "ToNewArray"             => "ArrayExact",
        "NewHash"                => "HashExact",
        "HashDup"                => "HashExact",
        "ToRegexp"               => "RegexpExact",
        "NewRange"               => "RangeExact",
        "NewRangeFixnum"         => "RangeExact",
        "ArrayLength"            => "CInt64",
        "IsA"                    => "BoolExact",
        "BoxBool"                => "BoolExact",
        "BoxFixnum"              => "Fixnum",
        "UnboxFixnum"            => "CInt64",
        "StringIntern"           => "Symbol",
        "ObjectAlloc"            => "HeapBasicObject",
        "AnyToString"            => "String",
        "LoadPC"                 => "CPtr",
        "LoadEC"                 => "CPtr",
        "IsNil"                  => "CBool",
        "IsMethodCFunc"          => "CBool",
        "IsBitEqual"             => "CBool",
        "IsBitNotEqual"          => "CBool",
        "Test"                   => "CBool",
        "ArrayInclude"           => "BoolExact",
        "DupArrayInclude"        => "BoolExact",
        "IsBlockGiven"           => "BoolExact",
        "FixnumBitCheck"         => "BoolExact",
        "ArrayHash"              => "Fixnum",
        "ArrayPackBuffer"        => "String",
        "GetLocal"               => "BasicObject",
        "GetIvar"                => "BasicObject",
        "GetClassVar"            => "BasicObject",
        "LoadSelf"               => "BasicObject",
        "GetConstantPath"        => "BasicObject",
        "PutSpecialObject"       => "BasicObject",
        "ArrayArefFixnum"        => "BasicObject",
        "ArrayPop"               => "BasicObject",
        "HashAref"               => "BasicObject",
        "ObjToString"            => "BasicObject",
        "Send"                   => "BasicObject",
        "SendWithoutBlock"       => "BasicObject",
        "SendWithoutBlockDirect" => "BasicObject",
        "SendForward"            => "BasicObject",
        "InvokeSuper"            => "BasicObject",
        "InvokeBlock"            => "BasicObject",
        "GetSpecialSymbol"       => "BasicObject",
        "GetSpecialNumber"       => "BasicObject",
      }

      # `Value(...)` operands of Const whose Ruby type is visible in the dump.
      CONST_VALUE_TYPES = {
        "nil"   => "NilClass",
        "true"  => "TrueClass",
        "false" => "FalseClass",
      }

      CONST_OPERAND_TYPES = {
        "CPtr"    => "CPtr",
        "CDouble" => "CDouble",
        "CBool"   => "CBool",
        "CInt64"  => "CInt64",
        "CInt32"  => "CInt32",
        "CInt16"  => "CInt16",
        "CInt8"   => "CInt8",
        "CUInt64" => "CUInt64",
        "CUInt32" => "CUInt32",
        "CUInt16" => "CUInt16",
        "CUInt8"  => "CUInt8",
        "CShape"  => "CShape",
      }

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
        return "StringExact" if STRING_OPS.includes?(opcode)
        return "Fixnum" if opcode == "StringGetbyte" || opcode == "StringSetbyteFixnum"
        return const_result_type(instruction) if opcode == "Const"
        FIXED_RESULT_TYPES[opcode]?
      end

      private def const_result_type(instruction : Instruction) : String?
        operand = instruction.operands.first?
        return unless operand
        prefix, inner = split_const_operand(operand)
        return CONST_VALUE_TYPES[inner]? if prefix == "Value" && CONST_VALUE_TYPES.has_key?(inner)
        return "Fixnum" if prefix == "Value" && inner.matches?(/\A-?\d+\z/)
        return "RubyValue" if prefix == "Value"
        CONST_OPERAND_TYPES[prefix]?
      end

      private def split_const_operand(operand : String) : Tuple(String, String)
        open = operand.index('(')
        return {operand, ""} unless open && operand.ends_with?(")")
        {operand[0, open], operand[(open + 1)..-2]}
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

      # The ZJIT type DAG (zjit/src/hir_type/gen_hir_type.rb) that the audit
      # relies on. A nil value means the atom has no modelled supertypes, so
      # only an exact match accepts it.
      SUBTYPES = {
        "StringExact"     => ["String", "BasicObject"],
        "StringSubclass"  => ["String", "BasicObject"],
        "ArrayExact"      => ["Array", "BasicObject"],
        "ArraySubclass"   => ["Array", "BasicObject"],
        "HashExact"       => ["Hash", "BasicObject"],
        "HashSubclass"    => ["Hash", "BasicObject"],
        "RangeExact"      => ["Range", "BasicObject"],
        "RangeSubclass"   => ["Range", "BasicObject"],
        "RegexpExact"     => ["Regexp", "BasicObject"],
        "RegexpSubclass"  => ["Regexp", "BasicObject"],
        "SetExact"        => ["Set", "BasicObject"],
        "SetSubclass"     => ["Set", "BasicObject"],
        "ModuleExact"     => ["Module", "BasicObject"],
        "ModuleSubclass"  => ["Module", "BasicObject"],
        "Class"           => ["Module", "BasicObject"],
        "Fixnum"          => ["Integer", "Numeric", "BasicObject"],
        "Bignum"          => ["Integer", "Numeric", "BasicObject"],
        "Flonum"          => ["Float", "Numeric", "BasicObject"],
        "HeapFloat"       => ["Float", "Numeric", "BasicObject"],
        "TrueClass"       => ["BoolExact", "BasicObject"],
        "FalseClass"      => ["BoolExact", "BasicObject"],
        "NilClass"        => ["BasicObject"],
        "StaticSymbol"    => ["Symbol", "BasicObject"],
        "DynamicSymbol"   => ["Symbol", "BasicObject"],
        "Symbol"          => ["BasicObject"],
        "String"          => ["BasicObject"],
        "Array"           => ["BasicObject"],
        "Hash"            => ["BasicObject"],
        "Range"           => ["BasicObject"],
        "Regexp"          => ["BasicObject"],
        "Set"             => ["BasicObject"],
        "Module"          => ["BasicObject"],
        "Integer"         => ["Numeric", "BasicObject"],
        "Float"           => ["Numeric", "BasicObject"],
        "Numeric"         => ["BasicObject"],
        "BasicObject"     => ["RubyValue"],
        "HeapBasicObject" => ["BasicObject", "RubyValue"],
        "HeapObject"      => ["Object", "BasicObject", "RubyValue"],
        "Object"          => ["BasicObject", "RubyValue"],
        "RubyValue"       => ["Any"],
        "Undef"           => ["RubyValue", "Any"],
        "CBool"           => ["CValue", "Any"],
        "CPtr"            => ["CValue", "Any"],
        "CDouble"         => ["CValue", "Any"],
        "CInt64"          => ["CSigned", "CInt", "CValue", "Any"],
        "CInt32"          => ["CSigned", "CInt", "CValue", "Any"],
        "CInt16"          => ["CSigned", "CInt", "CValue", "Any"],
        "CInt8"           => ["CSigned", "CInt", "CValue", "Any"],
        "CUInt64"         => ["CUnsigned", "CInt", "CValue", "Any"],
        "CUInt32"         => ["CUnsigned", "CInt", "CValue", "Any"],
        "CUInt16"         => ["CUnsigned", "CInt", "CValue", "Any"],
        "CUInt8"          => ["CUnsigned", "CInt", "CValue", "Any"],
        "CShape"          => ["CUnsigned", "CInt", "CValue", "Any"],
        "CSigned"         => ["CInt", "CValue", "Any"],
        "CUnsigned"       => ["CInt", "CValue", "Any"],
        "CInt"            => ["CValue", "Any"],
        "CValue"          => ["Any"],
        "Any"             => [] of String,
      }

      private def atom_covered?(atom : String, expected : Array(String)) : Bool
        return true if expected.includes?(atom) || expected.includes?("Any")
        supertypes(atom).any? { |supertype| expected.includes?(supertype) }
      end

      private def supertypes(atom : String) : Array(String)
        seen = Set(String).new
        pending = [atom]
        while current = pending.pop?
          SUBTYPES[current]?.try(&.each do |supertype|
            next if seen.includes?(supertype) || supertype == atom
            seen << supertype
            pending << supertype
          end)
        end
        seen.to_a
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
