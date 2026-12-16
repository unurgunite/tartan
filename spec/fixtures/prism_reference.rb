# Dumps prism's own syntax tree for the files named on the command line, in a
# canonical shape the Crystal spec compares our decoder against.
gem "prism", "2.2.0"
require "prism"
require "json"

def prism_value(value, allowed_for)
  case value
  when Prism::Node
    prism_node(value, allowed_for)
  when Prism::Location
    { "location" => [value.start_offset, value.length] }
  when Symbol
    { "constant" => value.to_s }
  when String
    { "string" => value }
  when Array
    value.map { |item| prism_value(item, allowed_for) }
  when Integer, Float, TrueClass, FalseClass, NilClass
    value
  else
    raise "unsupported prism field value #{value.class}"
  end
end

schema = JSON.parse(File.read(ARGV.shift))
allowed_for = ->(node) { schema[node.class.name.split("::").last] || abort("unknown prism node #{node.class.name}") }

def prism_node(node, allowed_for)
  fields = {}
  allowed = allowed_for.call(node)
  node.deconstruct_keys(nil).each do |key, value|
    next if key == :node_id || key == :location
    name = key.to_s
    next unless allowed.include?(name)
    fields[name] = prism_value(value, allowed_for)
  end
  sorted = fields.keys.sort.to_h { |key| [key, fields[key]] }
  { "type" => node.class.name.split("::").last, "id" => node.node_id,
    "location" => [node.location.start_offset, node.location.length], "fields" => sorted }
end

files = ARGV.map do |path|
  result = Prism.parse_file(path)
  abort "#{path}: #{result.errors.map(&:message).join("; ")}" unless result.success?
  { "file" => path, "root" => prism_node(result.value, allowed_for) }
end
puts JSON.generate(files)
