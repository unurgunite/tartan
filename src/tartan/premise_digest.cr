require "digest/sha256"

require "./frontends/ruby/serializer"
require "./frontends/ruby/node_table"

module Tartan
  # A digest of a Ruby definition that ignores source formatting.
  #
  # Premises and declarations name Ruby methods, but a method can be reopened or
  # monkeypatched.  The active definition is the last one in load order.  Its
  # Prism tree, serialized over the fixed node table with locations and node ids
  # removed, changes when the body changes and stays the same when only
  # whitespace or comments change.
  module PremiseDigest
    # One Ruby method definition with its source provenance.
    struct Definition
      getter owner : String
      getter method : String
      getter? class_method : Bool
      getter file : String
      getter line : Int32
      getter digest : String

      def initialize(
        @owner : String,
        @method : String,
        @class_method : Bool,
        @file : String,
        @line : Int32,
        @digest : String,
      )
      end

      def symbol : String
        class_method? ? "#{owner}.#{method}" : "#{owner}##{method}"
      end

      def key : String
        "#{owner}/#{method}/#{class_method?}"
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "symbol", symbol
          json.field "owner", owner
          json.field "method", method
          json.field "class_method", class_method?
          json.field "file", file
          json.field "line", line
          json.field "digest", digest
        end
      end
    end

    extend self

    # First Prism parse error in a source, or nil when it parses cleanly.
    def parse_error(source : String) : String?
      serializer = Frontends::Ruby::Serializer.new(source, Frontends::Ruby::Prism.serialize(source))
      serializer.errors.first?
    end

    # Definitions in one file in source order.
    def definitions(source : String, file : String = "") : Array(Definition)
      root = Frontends::Ruby::Serializer.parse(source)
      found = [] of Definition
      walk(root, nil, false, source, file, found)
      found
    end

    # The active definition for every symbol across files in load order.
    def active_for_sources(sources : Array(Tuple(String, String))) : Array(Definition)
      active = {} of String => Definition
      sources.each do |file, source|
        definitions(source, file).each { |definition| active[definition.key] = definition }
      end
      active.values.sort_by!(&.symbol)
    end

    # The active definition for a symbol, or nil when the file does not define it.
    def find(symbol : String, source : String, file : String = "") : Definition?
      definitions(source, file).reverse.find { |definition| definition.symbol == symbol }
    end

    # Canonical serialization of a node, excluding source locations and ids.
    def digest(node : Frontends::Ruby::Serializer::Node, source : String = "") : String
      Digest::SHA256.hexdigest(tree_text(node, source))
    end

    private def tree_text(node : Frontends::Ruby::Serializer::Node, source : String) : String
      String.build { |io| write_node(node, source, io) }
    end

    private def write_node(node : Frontends::Ruby::Serializer::Node, source : String, io : IO) : Nil
      io << "node:" << node.name << ':' << node.flags << '{'
      definition = Frontends::Ruby::NodeTable::DEFINITIONS[node.type - 1]?
      if definition
        definition.fields.each do |field|
          next if location_field?(field.type)
          next unless node.fields.has_key?(field.name)

          io << field.name << '='
          write_value(node.fields[field.name], source, io)
          io << ';'
        end
      else
        node.fields.keys.sort!.each do |name|
          io << name << '='
          write_value(node.fields[name], source, io)
          io << ';'
        end
      end
      io << '}'
    end

    private def location_field?(type : Frontends::Ruby::NodeTable::FieldType) : Bool
      type.location? || type.optional_location?
    end

    private def write_value(value : Frontends::Ruby::Serializer::Value, source : String, io : IO) : Nil
      case value
      when Frontends::Ruby::Serializer::Node
        write_node(value, source, io)
      when Array(Frontends::Ruby::Serializer::Node?), Array(String)
        write_list(value, source, io)
      when String
        io << "s" << value.bytesize << ':' << value
      when Bool, Int32, Int64, Float64
        io << value.to_s
      when Nil
        io << "nil"
      else
        io << value.to_s
      end
    end

    private def write_list(values : Array(Frontends::Ruby::Serializer::Node?) | Array(String), source : String, io : IO) : Nil
      io << '['
      values.each_with_index do |item, index|
        io << ',' if index.positive?
        write_value(item, source, io)
      end
      io << ']'
    end

    private def walk(
      node : Frontends::Ruby::Serializer::Node?,
      owner : String?,
      class_method : Bool,
      source : String,
      file : String,
      found : Array(Definition),
    ) : Nil
      return unless node

      case node.name
      when "ClassNode", "ModuleNode"
        nested = class_owner(node, owner)
        each_child(node) { |child| walk(child, nested, class_method, source, file, found) }
      when "SingletonClassNode"
        each_child(node) { |child| walk(child, owner, true, source, file, found) }
      when "DefNode"
        record_definition(node, owner, class_method, source, file, found)
      else
        each_child(node) { |child| walk(child, owner, class_method, source, file, found) }
      end
    end

    private def record_definition(
      node : Frontends::Ruby::Serializer::Node,
      owner : String?,
      class_method : Bool,
      source : String,
      file : String,
      found : Array(Definition),
    ) : Nil
      name = node.string?("name") || return
      singleton = class_method || !node.node?("receiver").nil?
      found << Definition.new(
        owner || "Object",
        name,
        singleton,
        file,
        line_for(source, node.location.start),
        digest(node, source),
      )
      each_child(node) { |child| walk(child, owner, class_method, source, file, found) }
    end

    private def each_child(node : Frontends::Ruby::Serializer::Node, &) : Nil
      node.fields.each_value do |value|
        case value
        when Frontends::Ruby::Serializer::Node
          yield value
        when Array(Frontends::Ruby::Serializer::Node?)
          value.each do |item|
            yield item if item
          end
        end
      end
    end

    private def class_owner(node : Frontends::Ruby::Serializer::Node, parent : String?) : String
      raw = constant_name(node.node?("constant_path")) || node.string?("name") || "Object"
      raw = raw.lstrip("::")
      return raw if raw.includes?("::") || parent.nil?

      "#{parent}::#{raw}"
    end

    private def constant_name(node : Frontends::Ruby::Serializer::Node?) : String?
      return unless node

      case node.name
      when "ConstantReadNode", "ConstantTargetNode"
        node.string?("name")
      when "ConstantPathNode"
        parent = constant_name(node.node?("parent"))
        name = node.string?("name")
        return parent unless name
        return name unless parent

        "#{parent}::#{name}"
      end
    end

    private def line_for(source : String, offset : Int32) : Int32
      return 1 if offset <= 0

      source.byte_slice(0, offset).to_s.count('\n') + 1
    end
  end
end
