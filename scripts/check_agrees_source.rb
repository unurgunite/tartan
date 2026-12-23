#!/usr/bin/env ruby
# frozen_string_literal: true

# Ties each source-level agreement fixture to a real run under CRuby or Crystal.
#
# The expected class follows the method's return type in the theorem, and the
# expected value is pinned here so a changed program cannot stay green while
# keeping the same type.

require 'fileutils'
require 'json'
require 'open3'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
BINARY = File.expand_path(ENV.fetch('TARTAN_BIN', 'bin/tartan'), ROOT)
FIXTURE_DIR = File.join(ROOT, 'spec', 'fixtures', 'agrees')

EXPECTED = {
  'let_form.rb' => {
    'Sample#let_form' => [[[], 'Integer', '7']]
  },
  'return_form.rb' => {
    'Sample#return_form' => [[[], 'FalseClass', 'false']]
  },
  'ite_form.cr' => {
    'Sample#ite_form' => [
      [[true], 'Integer', '1'],
      [[false], 'Integer', '0']
    ]
  },
  'var_form.cr' => {
    'Sample#var_form' => [
      [['text'], 'String', '"text"'],
      [[''], 'String', '""']
    ]
  },
  'narrow_form.rb' => {
    'Sample#narrow_form' => [
      [['text'], 'String', '"text"'],
      [[0], 'String', '"other"'],
      [[nil], 'String', '"other"']
    ]
  },
  'effect_form.cr' => {
    'Sample#effect_form' => [
      [[0], 'String', '"0"'],
      [[7], 'String', '"7"']
    ]
  },
  'early_return.cr' => {
    'Sample#early_return' => [
      [[true], 'Integer', '1'],
      [[false], 'Integer', '2']
    ]
  },
  'nested_early_return.cr' => {
    'Sample#nested_return' => [
      [[true, true], 'Integer', '10'],
      [[false, true], 'Integer', '20'],
      [[false, false], 'Integer', '30']
    ]
  },
  'rescue_form.rb' => {
    'Sample#rescue_form' => [[[], 'Integer', '7']]
  },
  'loop_form.cr' => {
    'Sample#loop_form' => [[[false], 'Integer', '0']]
  },
  'phi_form.cr' => {
    'Sample#phi_form' => [
      [[0, 5], 'Integer', '0'],
      [[3, 5], 'Integer', '3']
    ]
  }
}.freeze

CLASS_BY_KIND = {
  'int' => ['Integer'],
  'float' => ['Float'],
  'string' => ['String'],
  'symbol' => ['Symbol'],
  'nil' => ['NilClass'],
  'bool' => %w[TrueClass FalseClass]
}.freeze

RUBY_DRIVER = <<~DRIVER
  require "json"

  target, meta_json, args_json = ARGV
  meta = JSON.parse(meta_json)
  args = JSON.parse(args_json)
  load target

  result = begin
    value =
      if meta["owner"].to_s.empty?
        Object.new.send(meta["name"], *args)
      elsif meta["class_method"]
        Object.const_get(meta["owner"]).public_send(meta["name"], *args)
      else
        owner = Object.const_get(meta["owner"])
        receiver = owner.is_a?(Class) ? owner.new : Object.new.extend(owner)
        receiver.send(meta["name"], *args)
      end
    { "ok" => true, "class" => value.class.name, "inspect" => value.inspect }
  rescue Exception => error
    { "ok" => false, "class" => error.class.name, "inspect" => error.message }
  end

  puts JSON.generate(result)
DRIVER

define_method(:symbol_for, lambda do |method|
  owner = method['owner']
  name = method['name']
  return name if owner.nil? || owner.empty?

  method['class_method'] ? "#{owner}.#{name}" : "#{owner}##{name}"
end)

define_method(:allowed_classes, lambda do |type|
  case type['kind']
  when 'int', 'float', 'string', 'symbol', 'nil', 'bool'
    CLASS_BY_KIND[type['kind']]
  when 'union'
    Array(type['members']).flat_map { |member| allowed_classes(member) }.uniq
  when 'top'
    :any
  end
end)

define_method(:translate, lambda do |path|
  out, err, = Open3.capture3(BINARY, 'ir', path, '--format', 'json', chdir: ROOT)
  return [nil, "could not translate #{path}: #{err.strip}"] if out.strip.empty?

  [JSON.parse(out), nil]
rescue JSON::ParserError => e
  [nil, "invalid IR JSON for #{path}: #{e.message}"]
end)

define_method(:normalize_class, lambda do |observed|
  case observed['class']
  when 'Int32', 'Int64', 'UInt32', 'UInt64' then 'Integer'
  when 'Float32', 'Float64' then 'Float'
  when 'Nil' then 'NilClass'
  when 'Bool' then observed['inspect'] == 'true' ? 'TrueClass' : 'FalseClass'
  else observed['class']
  end
end)

define_method(:observation_for, lambda do |path, method, args, driver, crystal_binary|
  meta = { 'name' => method.fetch('name'), 'owner' => method['owner'], 'class_method' => method['class_method'] }
  output, error, status =
    if crystal_binary
      Open3.capture3(crystal_binary, JSON.generate(args))
    else
      Open3.capture3('ruby', '--disable-gems', driver, path, JSON.generate(meta), JSON.generate(args))
    end
  raise "#{File.basename(path)} failed to run: #{error.strip}" unless status.success?

  line = output.lines.reverse.find { |item| item.strip.start_with?('{') }
  raise "#{File.basename(path)} produced no observation" unless line

  observed = JSON.parse(line)
  observed['class'] = normalize_class(observed)
  observed
end)

define_method(:crystal_cast, lambda do |type, argument|
  case type.fetch('kind')
  when 'int' then "#{argument}.as_i.to_i32"
  when 'float' then "#{argument}.as_f"
  when 'string' then "#{argument}.as_s"
  when 'bool' then "#{argument}.as_bool"
  when 'nil' then 'nil'
  else raise "no Crystal cast for #{type.fetch('kind')}"
  end
end)

define_method(:build_crystal, lambda do |path, method, directory|
  name = method.fetch('name')
  owner = method['owner'].to_s
  params = method.fetch('params', []).each_with_index.map do |param, index|
    crystal_cast(param.fetch('type'), "args[#{index}]")
  end
  receiver = owner.empty? || method['class_method'] ? owner : "#{owner}.new"
  call =
    if method['class_method']
      "#{owner}.#{name}(#{params.join(', ')})"
    else
      "#{receiver}.#{name}(#{params.join(', ')})"
    end
  driver = <<~CRYSTAL
    require "json"
    #{File.read(path)}
    args = JSON.parse(ARGV[0]).as_a
    result = begin
      value = #{call}
      {"ok" => true, "class" => value.class.name, "inspect" => value.inspect}
    rescue ex
      {"ok" => false, "class" => ex.class.name, "inspect" => ex.message}
    end
    puts result.to_json
  CRYSTAL
  driver_path = File.join(directory, 'driver.cr')
  binary = File.join(directory, 'driver')
  File.write(driver_path, driver)
  _output, error, status = Open3.capture3('crystal', 'build', driver_path, '-o', binary)
  return [nil, "does not compile under Crystal: #{error.lines.first.to_s.strip}"] unless status.success?

  [binary, nil]
end)

define_method(:check_certificate, lambda do |method|
  Dir.mktmpdir('tartan-agrees-source-cert') do |dir|
    method_path = File.join(dir, 'method.json')
    File.write(method_path, JSON.generate(method))
    out, err, status = Open3.capture3(BINARY, 'cert', method_path, '--cert-dir', dir, chdir: ROOT)
    unless status.success?
      return "cert failed for #{symbol_for(method)}: #{(err.empty? ? out : err).strip}"
    end

    bundles = Dir.glob(File.join(dir, '*')).select { |path| File.directory?(path) }
    return "expected one certificate bundle for #{symbol_for(method)}, found #{bundles.size}" unless bundles.size == 1

    bundle = bundles.first
    manifest = JSON.parse(File.read(File.join(bundle, 'manifest.json')))
    return "verdict is #{manifest['verdict']}, expected proven" unless manifest['verdict'] == 'proven'
    unless File.binread(File.join(bundle, 'Module.lean')).include?('_agrees')
      return "proven method #{symbol_for(method)} has no _agrees theorem"
    end

    check_out, check_err, check_status = Open3.capture3(BINARY, 'cert', '--check', bundle, chdir: ROOT)
    unless check_status.success?
      return "cert --check failed for #{symbol_for(method)}: #{(check_err.empty? ? check_out : check_err).strip}"
    end

    nil
  end
end)

define_method(:check_fixture, lambda do |fixture_dir, relative, driver, failures, counters|
  path = File.join(fixture_dir, relative)
  unless File.file?(path)
    failures << "#{relative}: fixture is missing"
    return
  end
  counters[:fixtures] += 1
  methods, error = translate(path)
  if error
    failures << "#{relative}: #{error}"
    return
  end
  expected = EXPECTED.fetch(relative)
  by_symbol = {}
  methods.each { |method| by_symbol[symbol_for(method)] = method }
  missing = expected.keys - by_symbol.keys
  extra = by_symbol.keys - expected.keys
  failures << "#{relative}: no observation for #{missing.sort.join(', ')}" unless missing.empty?
  failures << "#{relative}: unexpected method #{extra.sort.join(', ')}" unless extra.empty?
  return unless missing.empty? && extra.empty?

  Dir.mktmpdir('tartan-agrees-source-run') do |dir|
    crystal_method = methods.first
    crystal_binary = nil
    if File.extname(path) == '.cr'
      crystal_binary, build_error = build_crystal(path, crystal_method, dir)
      if build_error
        failures << "#{relative}#{symbol_for(crystal_method)}: #{build_error}"
        next
      end
    end

    expected.each do |symbol, cases|
      method = by_symbol.fetch(symbol)
      counters[:methods] += 1
      cert_error = check_certificate(method)
      failures << "#{relative}#{symbol}: #{cert_error}" if cert_error
      classes = allowed_classes(method.fetch('return_type'))
      if classes != :any && classes.nil?
        failures << "#{relative}#{symbol}: return type is not backed by a runtime class"
        next
      end

      cases.each do |args, expected_class, expected_inspect|
        counters[:cases] += 1
        if classes != :any && !classes.include?(expected_class)
          failures << "#{relative}#{symbol} #{args.inspect}: expected class #{expected_class} " \
                      "is not below #{method['return_type']}"
          next
        end
        begin
          observed = observation_for(path, method, args, driver, crystal_binary)
        rescue StandardError => e
          failures << "#{relative}#{symbol} #{args.inspect}: #{e.message}"
          next
        end
        next if observed['ok'] && observed['class'] == expected_class && observed['inspect'] == expected_inspect

        failures << "#{relative}#{symbol} #{args.inspect}: expected #{expected_class} #{expected_inspect.inspect}, " \
                    "got #{observed['class']} #{observed['inspect'].inspect}"
      end
    end
  end
end)

define_method(:check_fixtures, lambda do |fixture_dir|
  failures = []
  counters = Hash.new(0)
  Dir.mktmpdir('tartan-agrees-source-driver') do |dir|
    driver = File.join(dir, 'driver.rb')
    File.write(driver, RUBY_DRIVER)
    EXPECTED.each_key do |relative|
      check_fixture(fixture_dir, relative, driver, failures, counters)
    end
  end
  [failures, counters]
end)

define_method(:summary_line, lambda do |counters, failures|
  "agrees_source: fixtures=#{counters[:fixtures]} methods=#{counters[:methods]} " \
    "cases=#{counters[:cases]} failures=#{failures.length}"
end)

define_method(:run_self_test, lambda do |fixture_dir|
  Dir.mktmpdir('tartan-agrees-source-self-test') do |dir|
    copy = File.join(dir, 'agrees')
    FileUtils.cp_r(fixture_dir, copy)
    mutated = File.join(copy, 'let_form.rb')
    source = File.read(mutated)
    if source.include?('value = 7')
      File.write(mutated, source.sub('value = 7', 'value = 8'))
    else
      warn 'agrees_source self-test: let_form.rb no longer binds value = 7'
      return 1
    end
    driver = File.join(dir, 'driver.rb')
    File.write(driver, RUBY_DRIVER)
    failures = []
    counters = Hash.new(0)
    check_fixture(copy, 'let_form.rb', driver, failures, counters)
    if failures.any? { |item| item.include?('expected Integer "7", got Integer "8"') }
      puts 'agrees_source self-test: mutated program caught'
      return 0
    end
    warn "agrees_source self-test: mutation was not caught (#{failures.length} failures)"
    return 1
  end
end)

if ARGV.include?('--self-test')
  failures, counters = check_fixtures(FIXTURE_DIR)
  failures.each { |failure| warn "agrees_source: #{failure}" }
  unless failures.empty?
    puts summary_line(counters, failures)
    exit 1
  end
  puts summary_line(counters, failures)
  exit run_self_test(FIXTURE_DIR)
end

unless ARGV.empty?
  warn "agrees_source: unknown option #{ARGV.first}"
  exit 2
end

unless File.executable?(BINARY)
  warn "agrees_source: tartan binary not found: #{BINARY}"
  exit 2
end

failures, counters = check_fixtures(FIXTURE_DIR)
failures.each { |failure| warn "agrees_source: #{failure}" }
puts summary_line(counters, failures)
exit(failures.empty? ? 0 : 1)
