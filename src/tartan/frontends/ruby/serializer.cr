require "big"
require "./prism"
require "./node_table"

module Tartan::Frontends::Ruby
  # Decodes prism's serialized syntax tree.
  #
  # The format is documented in prism's docs/serialization.md: a header, then a
  # postfix-ordered node stream, then a constant pool. Nodes only carry byte
  # offsets, so the original source is kept alongside the tree.
  class Serializer
    class Error < Exception
    end

    # Byte range in the original source.
    struct Location
      getter start : Int32
      getter length : Int32

      def initialize(@start : Int32, @length : Int32)
      end

      def stop : Int32
        @start + @length
      end
    end

    # A decoded node. Fields the format marks as children are already resolved
    # into `fields`; everything else is a scalar read from the stream.
    class Node
      getter type : Int32
      getter name : String
      getter id : Int32
      getter location : Location
      getter flags : Int32
      getter fields : Hash(String, Value)

      def initialize(@type : Int32, @name : String, @id : Int32, @location : Location, @flags : Int32, @fields : Hash(String, Value))
      end

      def [](name : String) : Value
        @fields[name]? || raise Error.new("#{@name} has no field #{name}")
      end

      def node?(name : String) : Node?
        @fields[name]?.as?(Node)
      end

      def nodes(name : String) : Array(Node?)
        @fields[name]?.as?(Array(Node?)) || [] of Node?
      end

      def location?(name : String) : Location?
        @fields[name]?.as?(Location?)
      end

      def string?(name : String) : String?
        @fields[name]?.as?(String?)
      end

      def int?(name : String) : Int64?
        case value = @fields[name]?
        when Int32 then value.to_i64
        when Int64 then value
        end
      end

      # An integer field that does not fit Int64, kept as a big integer so
      # the decoder does not overflow on literals like Int64::MIN or 2**63.
      def big_int?(name : String) : BigInt?
        @fields[name]?.as?(BigInt)
      end

      def float?(name : String) : Float64?
        @fields[name]?.as?(Float64)
      end

      # Raises when the field is absent or holds a different shape, so callers
      # do not have to force nil.
      def fetch_node(name : String) : Node
        node?(name) || raise Error.new("#{@name}.#{name} is not a node")
      end

      def fetch_nodes(name : String) : Array(Node)
        nodes(name).compact
      end

      def to_s(io : IO) : Nil
        io << @name << '(' << @id << ')'
      end
    end

    alias Present = Bool | Int32 | Int64 | BigInt | Float64 | String | Location | Node | Array(Node?) | Array(String)
    alias Value = Present?

    # Header fields TARTAN cares about. The rest is validated and skipped.
    getter version : String
    getter encoding : String
    getter start_line : Int32
    getter errors : Array(String)
    getter warnings : Array(String)

    @content_pool_offset = 0
    @content_pool_size = 0

    def initialize(@source : String, @bytes : Bytes)
      @position = 0
      @constants = [] of String
      @version = "0.0.0"
      @encoding = "UTF-8"
      @start_line = 1
      @errors = [] of String
      @warnings = [] of String
      read_header
      read_constant_pool
      @root = read_nodes
    end

    def self.parse(source : String) : Node
      new(source, Prism.serialize(source)).root
    end

    # Root node of the tree, a `ProgramNode` for any parseable input.
    getter root : Node

    # Source text covered by a location.
    def slice(location : Location) : String
      @source.byte_slice(location.start, location.length)
    end

    private def read_header
      read_tree_header
      read_diagnostics_header
    end

    private def read_tree_header
      magic = take(5)
      raise Error.new("not a serialized prism tree") unless String.new(magic) == "PRISM"

      major = take(1)[0]
      minor = take(1)[0]
      patch = take(1)[0]
      @version = "#{major}.#{minor}.#{patch}"
      expected = Prism::VERSION.split('.').map(&.to_i)
      unless [major, minor, patch] == expected
        raise Error.new("prism #{@version} does not match the pinned #{Prism::VERSION}")
      end

      read_byte # semantics-only flag
      @encoding = read_string
      @start_line = read_varsint
      take(8)                             # source checksum
      read_varuint.times { read_varuint } # newline offsets
    end

    private def read_diagnostics_header
      read_comments
      read_comment_attachments
      read_magic_comments
      read_optional_location # __END__ contents
      @errors = read_diagnostics
      @warnings = read_diagnostics
      read_byte # continuable flag
      @content_pool_offset = read_uint32
      pool_size = read_varuint
      @content_pool_size = pool_size
    end

    private def read_comments
      read_varuint.times do
        kind = read_varuint
        raise Error.new("unknown comment type #{kind}") unless kind <= 1
        read_location
      end
    end

    private def read_comment_attachments
      read_varuint.times do
        read_varuint
        read_varuint.times { read_varuint }
      end
    end

    private def read_magic_comments
      read_varuint.times do
        read_location
        read_location
      end
    end

    private def read_diagnostics
      Array(String).new(read_varuint) do
        read_varuint # diagnostic type id
        message = read_string
        read_location
        read_byte # level
        message
      end
    end

    private def read_nodes : Node
      stack = [] of Node?
      while @position < @content_pool_offset
        type = read_byte
        case type
        when 0
          stack << nil
        when 255
          # Lazy body marker: two lengths the reader of the field can ignore.
          take(8)
        else
          stack << read_node(type, stack)
        end
      end
      root = stack.pop?
      raise Error.new("serialized tree has no root node") if root.nil?
      stack.empty? || raise Error.new("serialized tree left #{stack.size} nodes unread")
      root
    end

    private def read_node(type : Int32, stack : Array(Node?)) : Node
      definition = NodeTable::DEFINITIONS[type - 1]? ||
                   raise Error.new("unknown node type #{type}")
      id = read_varuint
      location = read_location
      flags = read_varuint
      # `Hash.new` takes its capacity as a keyword, which CAT-038 does not see.
      # catalyst:disable CAT-038
      fields = Hash(String, Value).new(initial_capacity: definition.fields.size)
      pending = [] of Tuple(String, Int32)

      definition.fields.each do |field|
        case field.type
        in .node?, .optional_node?
          pending << {field.name, -1}
        in .node_list?
          pending << {field.name, read_varuint}
        in .location?, .optional_location?, .constant?, .optional_constant?,
           .constant_list?, .double?, .integer?, .u_int32?, .string?, .u_int8?
          fields[field.name] = read_scalar(field)
        end
      end

      resolve_children(definition, fields, pending, stack)
      Node.new(type, definition.name, id, location, flags, fields)
    end

    # Reads one non-child field. A `uint32` field is written as a
    # variable-length integer; only the header's pool offset is a real
    # four-byte read.
    private def read_scalar(field : NodeTable::Field) : Value
      case field.type
      in .location?                           then read_location
      in .optional_location?                  then read_optional_location
      in .constant?                           then constant(read_varuint - 1)
      in .optional_constant?                  then optional_constant
      in .constant_list?                      then Array(String).new(read_varuint) { constant(read_varuint - 1) }
      in .double?                             then read_double
      in .integer?                            then read_integer
      in .u_int32?                            then read_varuint
      in .string?                             then read_string
      in .u_int8?                             then read_byte
      in .node?, .optional_node?, .node_list? then raise Error.new("#{field.name} is a child field")
      end
    end

    private def optional_constant : String?
      index = read_varuint
      index == 0 ? nil : constant(index - 1)
    end

    # Children come off the stack in reverse field order, after every scalar
    # field of the record has been consumed.
    private def resolve_children(definition : NodeTable::Definition, fields : Hash(String, Value), pending : Array(Tuple(String, Int32)), stack : Array(Node?))
      pending.reverse_each do |(name, count)|
        if count < 0
          raise Error.new("#{definition.name}.#{name} has no child on the stack") if stack.empty?
          fields[name] = stack.pop
        else
          raise Error.new("#{definition.name}.#{name} expects #{count} children") if stack.size < count
          fields[name] = stack.pop(count)
        end
      end
    end

    private def read_constant_pool
      count = @content_pool_size
      return if count == 0

      raise Error.new("content pool offset #{@content_pool_offset} is outside the buffer") if @content_pool_offset > @bytes.size
      saved = @position
      @position = @content_pool_offset
      entries = Array(Tuple(Int32, Int32)).new(count)
      count.times { entries << {read_uint32, read_uint32} }
      @constants = entries.map do |(offset, length)|
        String.new(@bytes[offset, length])
      end
      @position = saved
    end

    private def constant(index : Int32) : String
      @constants[index]? || raise Error.new("constant #{index} is outside the pool")
    end

    private def take(count : Int32) : Bytes
      raise Error.new("unexpected end of the serialized tree") if @position + count > @bytes.size
      slice = @bytes[@position, count]
      @position += count
      slice
    end

    private def read_byte : Int32
      byte = @bytes[@position]?
      raise Error.new("unexpected end of the serialized tree") if byte.nil?
      @position += 1
      byte.to_i32
    end

    private def read_varuint : Int32
      value = read_byte
      return value if value < 128

      value -= 128
      shift = 0
      loop do
        byte = read_byte
        if byte < 128
          return value + (byte << (shift + 7))
        end
        shift += 7
        value += (byte - 128) << shift
      end
    end

    # A varuint whose value can use all 32 bits (an Integer's words).
    private def read_varuint32 : UInt32
      value = read_byte
      return value.to_u32 if value < 128

      value -= 128
      shift = 0
      loop do
        byte = read_byte
        return value.to_u32 + (byte.to_u32 << (shift + 7)) if byte < 128

        shift += 7
        value += (byte - 128) << shift
      end
    end

    private def read_varsint : Int32
      value = read_varuint
      (value >> 1) ^ -(value & 1)
    end

    private def read_uint32 : Int32
      take(4).to_unsafe.as(UInt32*).value.to_i32
    end

    private def read_double : Float64
      take(8).to_unsafe.as(Float64*).value
    end

    # Prism stores an Integer as a sign byte and 32-bit words. Decoding in
    # Int64 overflows on Int64::MIN and larger literals, so out-of-range
    # values are kept as BigInt for the adapter to report as unsupported.
    private def read_integer : Int64 | BigInt
      negative = read_byte != 0
      words = read_varuint
      value = BigInt.new(0)
      words.times do |index|
        value += BigInt.new(read_varuint32) << (index * 32)
      end
      value = -value if negative
      return value.to_i64 if value >= Int64::MIN && value <= Int64::MAX

      value
    end

    private def read_string : String
      length = read_varuint
      String.new(take(length))
    end

    private def read_location : Location
      start = read_varuint
      Location.new(start, read_varuint)
    end

    private def read_optional_location : Location?
      return if read_byte == 0
      read_location
    end
  end
end
