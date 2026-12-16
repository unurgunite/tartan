require "../spec_helper"
require "json"

# Our decoder must agree with the parser it decodes.  One decoder bug can turn a
# node into another shape without raising, so this walks prism's own tree and
# ours side by side over the repository corpus and any project corpus present.
private def prism_reference_ruby : String?
  candidates = [] of String
  if env = ENV["TARTAN_RUBY"]?
    candidates << env
  end
  candidates << "ruby"
  if home = ENV["HOME"]?
    candidates.concat(Dir.glob(File.join(home, ".rbenv/versions/*/bin/ruby")).sort!.reverse!)
  end
  candidates.find do |ruby|
    output = IO::Memory.new
    status = Process.run(
      ruby,
      ["-e", %(gem "prism", "2.2.0"; require "prism"; print Prism::VERSION)],
      output: output,
      error: Process::Redirect::Close,
    )
    status.success? && output.to_s == "2.2.0"
  end
end

private def prism_reference_files : Array(String)
  files = Dir.glob("corpus/{ruby,jit}/*.rb")
  docscribe = ENV["TARTAN_DOCSCRIBE_LIB"]? || File.expand_path("../docscribe/lib", Dir.current)
  files.concat(Dir.glob(File.join(docscribe, "**", "*.rb"))) if File.directory?(docscribe)
  files.sort
end

private def json_value(value : Tartan::Frontends::Ruby::Serializer::Value, type : Tartan::Frontends::Ruby::NodeTable::FieldType) : String
  case value
  when Nil          then "null"
  when Bool         then value ? "true" : "false"
  when Int32, Int64 then value.to_s
  when Float64      then value.to_json
  when String       then json_string(value, type)
  else                   json_compound(value)
  end
end

private def json_string(value : String, type : Tartan::Frontends::Ruby::NodeTable::FieldType) : String
  constant = type == Tartan::Frontends::Ruby::NodeTable::FieldType::Constant ||
             type == Tartan::Frontends::Ruby::NodeTable::FieldType::OptionalConstant
  constant ? %({"constant":#{value.to_json}}) : %({"string":#{value.to_json}})
end

private def json_compound(value) : String
  case value
  when Tartan::Frontends::Ruby::Serializer::Location
    %({"location":[#{value.start},#{value.length}]})
  when Tartan::Frontends::Ruby::Serializer::Node
    prism_node_json(value)
  when Array(Tartan::Frontends::Ruby::Serializer::Node?)
    "[" + value.map { |item| item ? prism_node_json(item) : "null" }.join(',') + "]"
  when Array(String)
    "[" + value.map { |item| %({"constant":#{item.to_json}}) }.join(',') + "]"
  else
    raise "unsupported decoded field value #{value.class}"
  end
end

private def prism_node_json(node : Tartan::Frontends::Ruby::Serializer::Node) : String
  definition = Tartan::Frontends::Ruby::NodeTable::DEFINITIONS[node.type - 1]
  types = definition.fields.to_h { |field| {field.name, field.type} }
  String.build do |io|
    io << %({"type":) << node.name.to_json
    io << %(,"id":) << node.id
    io << %(,"location":[) << node.location.start << ',' << node.location.length << ']'
    io << %(,"fields":{)
    names = node.fields.keys
    names.sort!
    names.each_with_index do |name, index|
      io << ',' if index > 0
      io << name.to_json << ':' << json_value(node.fields[name], types[name])
    end
    io << "}}"
  end
end

private def first_field_diff(left : JSON::Any, right : JSON::Any, path : String = "$") : String?
  if l = left.as_h?
    hash_diff(l, right.as_h, path)
  elsif l = left.as_a?
    array_diff(l, right.as_a, path)
  elsif left == right
    nil
  else
    "#{path}: #{left} != #{right}"
  end
end

private def hash_diff(left : Hash(String, JSON::Any), right : Hash(String, JSON::Any), path : String) : String?
  keys = (left.keys + right.keys).uniq
  keys.sort!
  keys.each do |key|
    unless left.has_key?(key) && right.has_key?(key)
      return "#{path}.#{key}: only on #{left.has_key?(key) ? "our" : "prism"} side"
    end
    if diff = first_field_diff(left[key], right[key], "#{path}.#{key}")
      return diff
    end
  end
  nil
end

private def array_diff(left : Array(JSON::Any), right : Array(JSON::Any), path : String) : String?
  return "#{path}: array length #{left.size} != #{right.size}" unless left.size == right.size
  left.each_with_index do |item, index|
    if diff = first_field_diff(item, right[index], "#{path}[#{index}]")
      return diff
    end
  end
  nil
end

describe "Ruby prism decoder" do
  it "matches prism's own tree over the corpus" do
    ruby = prism_reference_ruby
    pending!("ruby with prism 2.2.0 is not available") unless ruby
    reference = Tartan::Frontends::Ruby::Prism::VERSION
    reference.should eq("2.2.0")

    files = prism_reference_files
    files.size.should be >= 10
    script = File.expand_path("../fixtures/prism_reference.rb", __DIR__)
    fields = JSON.build do |json|
      json.object do
        Tartan::Frontends::Ruby::NodeTable::DEFINITIONS.each do |definition|
          json.field definition.name do
            json.array { definition.fields.each { |field| json.string(field.name) } }
          end
        end
      end
    end
    output = IO::Memory.new
    error = IO::Memory.new
    File.tempfile("prism-fields", ".json") do |file|
      file.print fields
      file.flush
      status = Process.run(ruby, [script, file.path] + files, output: output, error: error)
      raise "prism reference failed: #{error}" unless status.success?
    end
    expected = JSON.parse(output.to_s)

    expected.as_a.each do |entry|
      path = entry["file"].as_s
      root = Tartan::Frontends::Ruby::Serializer.parse(File.read(path))
      ours = JSON.parse(prism_node_json(root))
      reference = entry["root"]
      next if ours == reference
      diff = first_field_diff(ours, reference) || "trees differ"
      raise "prism decoder mismatch for #{path}: #{diff}"
    end
  end
end
