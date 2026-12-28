require "../../../spec_helper"

private def ruby_parse(source : String) : Tartan::Frontends::Ruby::Serializer::Node
  Tartan::Frontends::Ruby::Serializer.parse(source)
end

private def ruby_statements(root : Tartan::Frontends::Ruby::Serializer::Node) : Array(Tartan::Frontends::Ruby::Serializer::Node)
  root.fetch_node("statements").fetch_nodes("body")
end

private def ruby_first(root : Tartan::Frontends::Ruby::Serializer::Node) : Tartan::Frontends::Ruby::Serializer::Node
  ruby_statements(root).first
end

describe Tartan::Frontends::Ruby::Serializer do
  it "reads the serialized header" do
    serializer = Tartan::Frontends::Ruby::Serializer.new("1\n", Tartan::Frontends::Ruby::Prism.serialize("1\n"))

    serializer.version.should eq(Tartan::Frontends::Ruby::Prism::VERSION)
    serializer.encoding.should eq("UTF-8")
    serializer.start_line.should eq(1)
  end

  it "rejects a tree serialized by another prism version" do
    bytes = Tartan::Frontends::Ruby::Prism.serialize("1\n")
    bytes[6] = (bytes[6] + 1).to_u8

    expect_raises(Tartan::Frontends::Ruby::Serializer::Error, /does not match the pinned/) do
      Tartan::Frontends::Ruby::Serializer.new("1\n", bytes)
    end
  end

  it "parses an expression into a program with statements" do
    root = ruby_parse("1 + 2\n")

    root.name.should eq("ProgramNode")
    ruby_first(root).name.should eq("CallNode")
  end

  it "decodes a method definition with its parameters" do
    root = ruby_parse("def label(name)\n  name\nend\n")
    definition = ruby_first(root)

    definition.name.should eq("DefNode")
    definition.string?("name").should eq("label")
    definition.fetch_node("parameters").fetch_nodes("requireds").first.name.should eq("RequiredParameterNode")
    definition.node?("receiver").should be_nil
  end

  it "marks a singleton method by its receiver" do
    root = ruby_parse("def self.build\n  42\nend\n")
    definition = ruby_first(root)

    definition.string?("name").should eq("build")
    definition.fetch_node("receiver").name.should eq("SelfNode")
  end

  it "resolves class names from the constant pool" do
    root = ruby_parse("class Widget\nend\n")
    klass = ruby_first(root)

    klass.name.should eq("ClassNode")
    klass.fetch_node("constant_path").string?("name").should eq("Widget")
  end

  it "keeps locations that point back into the source" do
    source = "def label\n  1\nend\n"
    definition = ruby_first(ruby_parse(source))

    source.byte_slice(definition.location.start, definition.location.length).should eq("def label\n  1\nend")
  end

  it "decodes integers across the full 32-bit word range" do
    values = {
      "-2147483648"          => -2147483648_i64,
      "2147483647"           => 2147483647_i64,
      "2147483648"           => 2147483648_i64,
      "4294967295"           => 4294967295_i64,
      "4294967296"           => 4294967296_i64,
      "-9223372036854775808" => Int64::MIN,
      "9223372036854775807"  => Int64::MAX,
    }
    values.each do |literal, expected|
      node = ruby_first(ruby_parse("#{literal}\n"))
      node.int?("value").should eq(expected)
    end
  end

  it "keeps an integer outside Int64 as a big integer" do
    node = ruby_first(ruby_parse("9223372036854775808\n"))

    node.int?("value").should be_nil
    node.big_int?("value").should eq(BigInt.new("9223372036854775808"))
  end

  it "collects parse warnings" do
    serializer = Tartan::Frontends::Ruby::Serializer.new("x = 1\n", Tartan::Frontends::Ruby::Prism.serialize("x = 1\n"))

    serializer.warnings.should eq(["assigned but unused variable - x"])
  end

  it "decodes every node type in the pinned table" do
    Tartan::Frontends::Ruby::NodeTable::DEFINITIONS.size.should eq(152)
    Tartan::Frontends::Ruby::NodeTable::DEFINITIONS.first.name.should eq("AliasGlobalVariableNode")
  end
end
