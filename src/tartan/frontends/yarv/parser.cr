require "json"

module Tartan
  module Frontends
    # The YARV bytecode frontend.
    #
    # The parser reads the JSON produced by `scripts/yarv_dump.rb`, which
    # flattens `RubyVM::InstructionSequence#to_a` into one array of iseqs.  The
    # translator turns the straight-line subset into IR and checks call sites
    # against declarations.
    module YARV
      class ParseError < Exception
      end

      # The call metadata Ruby attaches to a send-like instruction.
      struct Calldata
        getter mid : String
        getter flag : Int64
        getter orig_argc : Int32

        def initialize(@mid : String, @flag : Int64, @orig_argc : Int32)
        end

        def args_simple? : Bool
          (flag & 0x10) != 0
        end

        def blockarg? : Bool
          (flag & 0x02) != 0
        end

        def splat? : Bool
          (flag & 0x01) != 0
        end
      end

      struct Instruction
        getter index : Int32
        getter opcode : String
        getter operands : Array(JSON::Any)
        getter calldata : Calldata?
        getter line : Int32

        def initialize(
          @index : Int32,
          @opcode : String,
          @operands : Array(JSON::Any),
          @calldata : Calldata?,
          @line : Int32,
        )
        end
      end

      class Iseq
        getter id : Int32
        getter name : String
        getter type : String
        getter path : String
        getter first_lineno : Int32
        getter locals : Array(String)
        getter params : JSON::Any
        getter catch_table : JSON::Any
        getter labels : Hash(String, Int32)
        getter instructions : Array(Instruction)

        def initialize(
          @id : Int32,
          @name : String,
          @type : String,
          @path : String,
          @first_lineno : Int32,
          @locals : Array(String),
          @params : JSON::Any,
          @catch_table : JSON::Any,
          @labels : Hash(String, Int32),
          @instructions : Array(Instruction),
        )
        end

        def method? : Bool
          type == "method"
        end
      end

      class Document
        getter path : String
        getter iseqs : Array(Iseq)

        def initialize(@path : String, @iseqs : Array(Iseq))
        end

        def methods : Array(Iseq)
          iseqs.select(&.method?)
        end

        def find(id : Int32) : Iseq?
          iseqs.find { |iseq| iseq.id == id }
        end
      end

      # Reads a flattened dump, written by `scripts/yarv_dump.rb` or a fixture.
      module Parser
        extend self

        def parse(text : String, origin : String = "<dump>") : Document
          root = JSON.parse(text)
          path = normalize_path(root["path"]?.try(&.as_s) || origin)
          list = root["iseqs"]?.try(&.as_a)
          raise ParseError.new("#{origin}: missing iseqs array") unless list
          iseqs = list.map { |item| parse_iseq(item, origin, path) }
          Document.new(path, iseqs)
        rescue ex : JSON::ParseException
          raise ParseError.new("#{origin}: #{ex.message}")
        end

        private def parse_iseq(item : JSON::Any, origin : String, path : String) : Iseq
          start_line = int_field(item, "first_lineno", origin)
          locals = (item["locals"]?.try(&.as_a) || [] of JSON::Any).map(&.as_s)
          labels = parse_labels(item["labels"]?, origin)
          instructions = (item["instructions"]?.try(&.as_a) || [] of JSON::Any).map do |entry|
            parse_instruction(entry, origin, start_line)
          end
          Iseq.new(
            int_field(item, "id", origin),
            item["name"].as_s,
            item["type"].as_s,
            normalize_path(item["path"]?.try(&.as_s) || path),
            start_line,
            locals,
            item["params"]? || JSON::Any.new({} of String => JSON::Any),
            item["catch_table"]? || JSON::Any.new([] of JSON::Any),
            labels,
            instructions,
          )
        end

        private def parse_labels(value : JSON::Any?, origin : String) : Hash(String, Int32)
          labels = {} of String => Int32
          return labels unless value
          value.as_h.each { |name, index| labels[name] = index.as_i }
          labels
        rescue
          raise ParseError.new("#{origin}: malformed labels")
        end

        private def parse_instruction(entry : JSON::Any, origin : String, start_line : Int32) : Instruction
          opcode = entry["opcode"]?.try(&.as_s)
          raise ParseError.new("#{origin}: instruction without opcode") unless opcode
          operands = entry["operands"]?.try(&.as_a) || [] of JSON::Any
          calldata = parse_calldata(entry["calldata"]?, origin)
          Instruction.new(
            entry["index"]?.try(&.as_i) || 0,
            opcode,
            operands,
            calldata,
            entry["line"]?.try(&.as_i) || start_line,
          )
        end

        private def parse_calldata(value : JSON::Any?, origin : String) : Calldata?
          return unless value
          return if value.raw.nil?
          mid = value["mid"]?.try(&.as_s)
          raise ParseError.new("#{origin}: calldata without mid") unless mid
          flag = value["flag"]?.try(&.as_i64) || 0_i64
          argc = value["orig_argc"]?.try(&.as_i) || 0
          Calldata.new(mid, flag, argc)
        end

        private def int_field(item : JSON::Any, name : String, origin : String) : Int32
          value = item[name]?
          raise ParseError.new("#{origin}: missing #{name}") unless value
          value.as_i
        rescue
          raise ParseError.new("#{origin}: malformed #{name}")
        end
      end

      # Unwraps a symbol encoded as `{"symbol": "name"}` by yarv_dump.rb.
      def self.symbol?(value : JSON::Any) : String?
        object = value.as_h?
        return unless object && object.size == 1
        object["symbol"]?.try(&.as_s)
      end

      def self.integer?(value : JSON::Any) : Int64?
        value.as_i64?
      rescue
        nil
      end

      def self.float?(value : JSON::Any) : Float64?
        value.as_f?
      rescue
        nil
      end
    end
  end
end

# Makes report paths stable across checkouts: an absolute path under the
# current directory becomes relative, anything else is left untouched.
def self.normalize_path(path : String) : String
  return path unless Path[path].absolute?
  cwd = Dir.current
  prefix = File.join(cwd, "")
  path.starts_with?(prefix) ? path[prefix.size..] : path
end
