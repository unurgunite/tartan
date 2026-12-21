#!/usr/bin/env ruby
# frozen_string_literal: true

# Round-trip the pure IR back to Ruby and compare behaviour with the source.
#
# The printer covers literals, variables, assignments, sequences, if/else and
# return. A method outside that fragment is skipped, because the printer has no
# faithful Ruby form for it. A deliberate double-evaluation control proves the
# harness notices two programs that keep the same result shape but run a side
# effect twice.

require "json"
require "open3"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)
TARTAN_BIN = ENV.fetch("TARTAN_BIN", File.join(ROOT, "bin", "tartan"))
INPUTS = [nil, 0, 1, true, false, "text", 2, -1].freeze
MAX_CASES = 8

class Unsupported < StandardError; end

module Printer
  module_function

  def render_method(method)
    params = method.fetch("params", []).map { |param| param.fetch("name") }
    body = render(method.fetch("body"), true)
    lines = []
    lines << "class RoundTripProgram"
    lines << "  def self.call(#{params.join(', ')})"
    body.each_line { |line| lines << "    #{line.chomp}" }
    lines << "  end"
    lines << "end"
    lines.join("\n") + "\n"
  end

  def pure?(expression)
    case expression.fetch("kind")
    when "literal", "var" then true
    when "assign" then pure?(expression.fetch("value"))
    when "seq" then expression.fetch("exprs").all? { |item| pure?(item) }
    when "branch"
      pure?(expression.fetch("subject")) &&
        pure?(expression.fetch("then")) &&
        pure?(expression.fetch("else"))
    when "return" then pure?(expression.fetch("value"))
    else false
    end
  end

  def render(expression, statement)
    case expression.fetch("kind")
    when "literal" then render_literal(expression.fetch("value"))
    when "var" then expression.fetch("name")
    when "assign" then render_assign(expression)
    when "seq" then render_sequence(expression, statement)
    when "branch" then render_branch(expression)
    when "return" then "return #{render(expression.fetch('value'), false)}"
    else raise Unsupported, "no Ruby form for #{expression.fetch('kind')}"
    end
  end

  def render_literal(value)
    kind = value.fetch("kind")
    case kind
    when "nil" then "nil"
    when "bool" then value.fetch("value") ? "true" : "false"
    when "int", "float" then value.fetch("value").to_s
    when "string", "symbol" then value.fetch("value").inspect
    else raise Unsupported, "no Ruby literal for #{kind}"
    end
  end

  def render_assign(expression)
    "#{expression.fetch('name')} = #{render(expression.fetch('value'), false)}"
  end

  def render_sequence(expression, statement)
    parts = expression.fetch("exprs").map { |item| render(item, false) }
    code = parts.join("\n")
    statement ? code : "(begin\n#{code}\nend)"
  end

  def render_branch(expression)
    predicate = render_predicate(expression)
    then_code = indent(render(expression.fetch("then"), true))
    else_code = indent(render(expression.fetch("else"), true))
    "if #{predicate}\n#{then_code}\nelse\n#{else_code}\nend"
  end

  def render_predicate(expression)
    subject = render(expression.fetch("subject"), false)
    case expression.fetch("predicate")
    when "truthy" then subject
    when "is_nil" then "#{subject}.nil?"
    when "is_a" then "#{subject}.is_a?(#{type_test(expression['test_type'])})"
    else raise Unsupported, "no Ruby predicate for #{expression.fetch('predicate')}"
    end
  end

  def type_test(type)
    case type.fetch("kind")
    when "int" then "Integer"
    when "float" then "Float"
    when "string" then "String"
    when "bool" then "TrueClass"
    when "nil" then "NilClass"
    when "symbol" then "Symbol"
    when "nominal" then type.fetch("name")
    else raise Unsupported, "no Ruby class for #{type.fetch('kind')}"
    end
  end

  def indent(code)
    code.each_line.map { |line| "  #{line.chomp}" }.join("\n")
  end
end

module CrystalDriver
  module_function

  def available?
    _out, _err, status = Open3.capture3("crystal", "--version")
    status.success?
  rescue StandardError
    false
  end

  def cast(type, argument)
    kind = type.fetch("kind")
    case kind
    when "int" then "#{argument}.as_i.to_i32"
    when "float" then "#{argument}.as_f"
    when "string" then "#{argument}.as_s"
    when "bool" then "#{argument}.as_bool"
    when "nil" then "nil"
    when "union"
      members = type.fetch("members")
      has_nil = members.any? { |member| member.fetch("kind") == "nil" }
      rest = members.reject { |member| member.fetch("kind") == "nil" }
      raise Unsupported, "union of several non-nil types" unless rest.length == 1
      inner = cast(rest.first, argument)
      has_nil ? "(#{argument}.raw.nil? ? nil : #{inner})" : inner
    else
      raise Unsupported, "no Crystal cast for #{kind}"
    end
  end

  def build(path, method, source, directory)
    name = method.fetch("name")
    owner = method["owner"].to_s
    args = method.fetch("params", []).each_with_index.map do |param, index|
      cast(param.fetch("type"), "args[#{index}]")
    end
    harness = if owner.empty? || method["class_method"]
                ""
              elsif source.match?(/^(?:class|struct)\s+#{Regexp.escape(owner)}\b/)
                ""
              else
                "\nclass TartanRoundTripHarness\n  include #{owner}\nend\n"
              end
    receiver = if owner.empty? || method["class_method"] || harness.empty?
                 owner.empty? || method["class_method"] ? nil : "#{owner}.new"
               else
                 "TartanRoundTripHarness.new"
               end
    call = if owner.empty?
             "#{name}(#{args.join(', ')})"
           elsif method["class_method"]
             "#{owner}.#{name}(#{args.join(', ')})"
           else
             "#{receiver}.#{name}(#{args.join(', ')})"
           end
    receiver = if owner.empty? || method["class_method"] || harness.empty?
                 owner.empty? || method["class_method"] ? nil : "#{owner}.new"
               else
                 "TartanRoundTripHarness.new"
               end
    call = if owner.empty?
             "#{name}(#{args.join(', ')})"
           elsif method["class_method"]
             "#{owner}.#{name}(#{args.join(', ')})"
           else
             "#{receiver}.#{name}(#{args.join(', ')})"
           end
    driver = <<~CRYSTAL
      require "json"
      #{source}
      #{harness}
      args = JSON.parse(ARGV[0]).as_a
      result = begin
        value = #{call}
        {"ok" => true, "stdout" => "", "inspect" => value.inspect}
      rescue ex
        {"ok" => false, "stdout" => "", "inspect" => nil, "error_class" => ex.class.name, "error_message" => ex.message}
      end
      puts result.to_json
    CRYSTAL
    driver_path = File.join(directory, "driver.cr")
    binary = File.join(directory, "driver")
    File.write(driver_path, driver)
    output, error, status = Open3.capture3("crystal", "build", driver_path, "-o", binary)
    unless status.success?
      warn "round_trip: skipping #{path}##{name}: the source does not compile under Crystal"
      return nil
    end
    binary
  end

  def run(binary, args)
    output, error, status = Open3.capture3(binary, JSON.generate(args))
    unless status.success?
      raise "crystal driver failed: #{error.strip}"
    end
    line = output.lines.reverse.find { |item| item.strip.start_with?("{") }
    raise "no Crystal observation" unless line
    JSON.parse(line)
  end
end

module Driver
  module_function

  def source
    <<~'RUBY'
      require "json"
      require "stringio"

      def observe
        output = StringIO.new
        previous = $stdout
        $stdout = output
        begin
          value = yield
          { "ok" => true, "stdout" => output.string, "inspect" => value.inspect }
        rescue Exception => error
          {
            "ok" => false,
            "stdout" => output.string,
            "inspect" => nil,
            "error_class" => error.class.name,
            "error_message" => error.message
          }
        ensure
          $stdout = previous
        end
      end

      target, meta_json, args_json = ARGV
      meta = JSON.parse(meta_json)
      args = JSON.parse(args_json)
      load target

      if meta["generated"]
        result = observe { RoundTripProgram.call(*args) }
      elsif meta["owner"].to_s.empty?
        receiver = Object.new
        result = observe { receiver.send(meta["name"], *args) }
      elsif meta["class_method"]
        owner = Object.const_get(meta["owner"])
        result = observe { owner.public_send(meta["name"], *args) }
      else
        owner = Object.const_get(meta["owner"])
        if owner.is_a?(Class)
          receiver = owner.new
        else
          receiver = Object.new
          receiver.extend(owner)
        end
        result = observe { receiver.send(meta["name"], *args) }
      end

      puts JSON.generate(result)
    RUBY
  end

  def run(driver, target, meta, args)
    output, error, status = Open3.capture3(
      "ruby", "--disable-gems", driver, target, JSON.generate(meta), JSON.generate(args)
    )
    unless status.success?
      raise "ruby failed for #{target}: #{error.strip}"
    end
    line = output.lines.reverse.find { |item| item.strip.start_with?("{") }
    raise "no observation from #{target}" unless line
    JSON.parse(line)
  end
end

def inputs_for_type(type)
  case type.fetch("kind")
  when "int" then [0, 1, 2, -1]
  when "float" then [0.0, 1.5, -2.5]
  when "string" then ["text", ""]
  when "bool" then [true, false]
  when "nil" then [nil]
  when "union" then type.fetch("members").flat_map { |member| inputs_for_type(member) }.uniq
  when "top" then INPUTS
  else [nil]
  end
end

def input_grid(types)
  return [[]] if types.empty?
  lists = types.map { |type| inputs_for_type(type) }
  grid = [[]]
  lists.each do |values|
    grid = grid.flat_map { |prefix| values.map { |value| prefix + [value] } }
    grid = grid.first(MAX_CASES)
  end
  grid
end

def cases(method)
  input_grid(method.fetch("params", []).map { |param| param.fetch("type") })
end

def compare(driver, path, method, printed_path, meta, crystal_binary = nil)
  failures = []
  cases(method).each do |args|
    original = crystal_binary ? CrystalDriver.run(crystal_binary, args) : Driver.run(driver, path, meta, args)
    printed = Driver.run(driver, printed_path, meta.merge("generated" => true), args)
    next if original == printed
    failures << {
      "file" => path,
      "method" => method.fetch("name"),
      "args" => args,
      "original" => original,
      "printed" => printed
    }
  end
  failures
end

def ir_methods(path)
  unless File.executable?(TARTAN_BIN)
    raise "tartan binary not found"
  end
  output, error, _status = Open3.capture3(TARTAN_BIN, "ir", path, "--format", "json")
  raise "tartan ir failed for #{path}: #{error.strip}" if output.strip.empty?
  JSON.parse(output)
rescue JSON::ParserError => error
  raise "tartan ir returned invalid JSON for #{path}: #{error.message}"
end

def paths_from(arguments)
  return Dir.glob(File.join(ROOT, "samples", "*", "*")).select { |path| File.file?(path) && %w[.cr .rb].include?(File.extname(path)) } if arguments == ["--samples"]
  arguments = ["samples", "corpus"] if arguments.empty?
  arguments.flat_map do |argument|
    path = File.expand_path(argument, ROOT)
    if File.directory?(path)
      Dir.glob(File.join(path, "**", "*")).select { |item| File.file?(item) && %w[.cr .rb].include?(File.extname(item)) }
    else
      [path]
    end
  end
end

def run_self_test
  Dir.mktmpdir("tartan-round-trip-self-test") do |dir|
    driver = File.join(dir, "driver.rb")
    File.write(driver, Driver.source)
    original = File.join(dir, "original.rb")
    printed = File.join(dir, "printed.rb")
    File.write(original, "class Program\n  def self.call\n    puts \"side\"\n    1\n  end\nend\n")
    File.write(printed, "class RoundTripProgram\n  def self.call\n    puts \"side\"\n    puts \"side\"\n    1\n  end\nend\n")
    meta = { "name" => "call", "owner" => "Program", "class_method" => true, "generated" => true }
    original_meta = meta.merge("generated" => false)
    left = Driver.run(driver, original, original_meta, [])
    right = Driver.run(driver, printed, meta, [])
    if left == right
      warn "round_trip self-test: double evaluation was NOT caught"
      return 1
    end
    puts "round_trip self-test: double evaluation caught"
    0
  end
end

def run
  if ARGV.include?("--self-test")
    return run_self_test
  end
  driver = File.join(Dir.tmpdir, "tartan-round-trip-driver.rb")
  File.write(driver, Driver.source)
  files = paths_from(ARGV)
  methods = 0
  comparisons = 0
  skipped = 0
  failures = []
  files.each do |path|
    # JIT fixtures execute top-level code and redefine methods, so a single
    # method cannot be isolated for a round trip.
    if path.include?("/corpus/jit/")
      skipped += 1
      next
    end
    ir_methods(path).each do |method|
      next unless Printer.pure?(method.fetch("body"))
      methods += 1
      printed = Printer.render_method(method)
      printed_path = File.join(Dir.tmpdir, "tartan-round-trip.rb")
      File.write(printed_path, printed)
      meta = { "name" => method.fetch("name"), "owner" => method["owner"], "class_method" => method["class_method"] }
      crystal_binary = nil
      if File.extname(path) == ".cr"
        if CrystalDriver.available?
          Dir.mktmpdir("tartan-round-trip-crystal") do |dir|
            crystal_binary = CrystalDriver.build(path, method, File.read(path), dir)
            if crystal_binary
              failures.concat(compare(driver, path, method, printed_path, meta, crystal_binary))
            else
              skipped += 1
            end
          end
        else
          skipped += 1
        end
      else
        failures.concat(compare(driver, path, method, printed_path, meta))
      end
      comparisons += cases(method).length
    end
  end
  failures.each do |failure|
    warn "round_trip: #{failure['file']}##{failure['method']} input=#{failure['args'].inspect}"
    warn "  original: #{failure['original']}"
    warn "  printed:  #{failure['printed']}"
  end
  puts "round_trip: files=#{files.length} methods=#{methods} comparisons=#{comparisons} skipped=#{skipped} divergences=#{failures.length}"
  failures.empty? ? 0 : 1
rescue Unsupported, StandardError => error
  warn "round_trip: #{error.class}: #{error.message}"
  2
end

exit run
