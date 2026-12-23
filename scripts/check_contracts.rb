#!/usr/bin/env ruby
# frozen_string_literal: true

# Checks that the bundled contracts still describe what Ruby and Crystal do.
#
# For every entry in contracts/*/core.json this drives representative receivers
# and arguments through the real runtime, checks the returned class, checks that
# the receiver and arguments were not mutated, and repeats the call to see that
# the result class is stable. Exceptions are counted separately: a contract
# describes the successful return value, not every domain of the method.
#
# Exit codes: 0 no mismatch, 1 mismatch, 2 setup or option error.

require 'json'
require 'open3'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)

RUBY_CONTRACTS = File.join(ROOT, 'contracts', 'ruby', 'core.json')
CRYSTAL_CONTRACTS = File.join(ROOT, 'contracts', 'crystal', 'core.json')

RUBY_CLASSES = {
  'Int' => [Integer],
  'Float' => [Float],
  'String' => [String],
  'Bool' => [TrueClass, FalseClass],
  'Array' => [Array],
  'Hash' => [Hash],
  'Rational' => [Rational],
  'Complex' => [Complex],
  'Object' => [Object]
}.freeze

RUBY_VALUES = {
  'Int' => [0, 1, 2, -1, 3, 7],
  'Float' => [0.0, 1.0, 2.5, -1.0, -2.5],
  'String' => ['', 'a', 'abc', 'hello world'],
  'Bool' => [true, false],
  'Array' => [[], [1], [1, 2, 3]],
  'Hash' => [{}, { 'a' => 1 }, { 'a' => 1, 'b' => 2 }],
  'Object' => [0, 'a', nil, true, [1], {}],
  'Regexp' => [/a/, /^h/]
}.freeze

CRYSTAL_CLASS_PREFIXES = {
  'Int' => %w[Int32 Int64],
  'Float' => ['Float64'],
  'String' => ['String'],
  'Bool' => ['Bool'],
  'Array' => ['Array('],
  'Hash' => ['Hash(']
}.freeze

CRYSTAL_VALUES = {
  'Int' => ['0', '1', '2', '-1'],
  'Float' => ['0.0', '1.0', '2.5', '-1.0'],
  'String' => ['""', '"a"', '"abc"'],
  'Bool' => %w[true false],
  'Array' => ['[1, 2, 3]', '([] of Int32)'],
  'Hash' => ['{"a" => 1}'],
  'Object' => ['"a"', '"z"']
}.freeze

OPERATORS = %w[+ - * / // % ** < <= == != > >= & | ^].freeze

define_method(:type_names, lambda do |type|
  type.to_s.split('|').map(&:strip).reject(&:empty?)
end)

define_method(:expected_ruby_classes, lambda do |type|
  classes = type_names(type).flat_map { |name| RUBY_CLASSES.fetch(name) { raise "unknown Ruby type #{name}" } }
  classes.uniq
end)

define_method(:expected_crystal_prefixes, lambda do |type|
  prefixes = type_names(type).flat_map do |name|
    CRYSTAL_CLASS_PREFIXES.fetch(name) do
      raise "unknown Crystal type #{name}"
    end
  end
  prefixes.uniq
end)

define_method(:load_entries, lambda do |path|
  document = JSON.parse(File.read(path))
  entries = document['entries']
  raise "#{path}: entries is not an array" unless entries.is_a?(Array)

  entries
end)

define_method(:key_for, lambda do |entry|
  "#{entry['receiver']}##{entry['method']}/#{entry['arity']}"
end)

define_method(:values_for, lambda do |type, table|
  type_names(type).flat_map { |name| table.fetch(name) { raise "unknown type #{name}" } }
end)

define_method(:ruby_call, lambda do |entry, receiver, arguments|
  receiver.__send__(entry['method'], *arguments)
end)

define_method(:ruby_snapshot, lambda do |value|
  Marshal.dump(value)
rescue TypeError
  value.inspect
end)

define_method(:check_ruby_entry, lambda do |entry, counters, failures|
  method_name = entry['method']
  receiver_values = RUBY_VALUES.fetch(entry['receiver']) { raise "unknown receiver #{entry['receiver']}" }
  params = entry['params'] || []
  argument_lists = if params.empty?
                     [[]]
                   else
                     params[0].nil? ? [[]] : values_for(params[0], RUBY_VALUES).map { |value| [value] }
                   end
  entry_successes = 0
  receiver_values.each do |receiver|
    unless receiver.respond_to?(method_name, false)
      failures << "#{key_for(entry)}: receiver #{receiver.inspect} does not respond"
      next
    end
    argument_lists.each do |arguments|
      counters[:calls] += 1
      receiver_copy = Marshal.load(Marshal.dump(receiver))
      argument_copies = Marshal.load(Marshal.dump(arguments))
      before = [ruby_snapshot(receiver_copy), ruby_snapshot(argument_copies)]
      begin
        result = ruby_call(entry, receiver_copy, argument_copies)
      rescue StandardError
        counters[:raises] += 1
        next
      end
      after = [ruby_snapshot(receiver_copy), ruby_snapshot(argument_copies)]
      counters[:successes] += 1
      entry_successes += 1
      if before != after
        counters[:mutations] += 1
        failures << "#{key_for(entry)}: mutated its input for #{receiver.inspect}, #{arguments.inspect}"
      end
      expected = expected_ruby_classes(entry['return_type'])
      unless expected.any? { |klass| result.is_a?(klass) }
        counters[:mismatches] += 1
        failures << "#{key_for(entry)}: #{receiver.inspect} #{method_name} #{arguments.inspect} " \
                    "returned #{result.class}, expected #{expected.join(' or ')}"
      end
      begin
        again = ruby_call(entry, Marshal.load(Marshal.dump(receiver)), Marshal.load(Marshal.dump(arguments)))
        if again.class != result.class
          counters[:nondeterministic] += 1
          failures << "#{key_for(entry)}: returned #{result.class} then #{again.class} for #{receiver.inspect}"
        end
      rescue StandardError
        counters[:raises] += 1
      end
    end
  end
  failures << "#{key_for(entry)}: every call raised or was skipped" if entry_successes.zero?
end)

define_method(:summary_line, lambda do |label, entries, counters, failures|
  format(
    'contracts: %s entries=%d calls=%d successes=%d raises=%d mismatches=%d mutations=%d ' \
    'nondeterministic=%d failures=%d',
    label, entries.size, counters[:calls], counters[:successes], counters[:raises],
    counters[:mismatches], counters[:mutations], counters[:nondeterministic], failures.size
  )
end)

define_method(:check_ruby, lambda do |entries, label = 'ruby'|
  counters = { calls: 0, successes: 0, raises: 0, mismatches: 0, mutations: 0, nondeterministic: 0 }
  failures = []
  entries.each { |entry| check_ruby_entry(entry, counters, failures) }
  puts summary_line(label, entries, counters, failures)
  failures.each { |failure| warn "contracts: #{failure}" }
  failures.empty?
end)

define_method(:crystal_expression, lambda do |entry, receiver = 'rv', argument = 'a0'|
  method_name = entry['method']
  arity = entry['arity']
  if method_name == '!'
    "(!#{receiver})"
  elsif OPERATORS.include?(method_name)
    "(#{receiver} #{method_name} #{argument})"
  elsif arity.zero?
    "#{receiver}.#{method_name}"
  else
    "#{receiver}.#{method_name}(#{argument})"
  end
end)

define_method(:crystal_literal_list, lambda do |type|
  values_for(type, CRYSTAL_VALUES)
end)

define_method(:crystal_program, lambda do |entries|
  lines = ['results = [] of String']
  entries.each_with_index do |entry, index|
    receiver_values = crystal_literal_list(entry['receiver'])
    params = entry['params'] || []
    argument_lists = if params.empty?
                       [nil]
                     else
                       crystal_literal_list(params[0])
                     end
    receiver_values.each do |receiver|
      argument_lists.each do |argument|
        lines << 'begin'
        lines << "  rv = #{receiver}"
        lines << "  a0 = #{argument}" if argument
        lines << '  rv_before = rv.inspect'
        lines << '  a0_before = a0.inspect' if argument
        lines << "  result = #{crystal_expression(entry)}"
        changed = argument ? '(rv.inspect != rv_before || a0.inspect != a0_before)' : '(rv.inspect != rv_before)'
        lines << "  mutated = #{changed}"
        lines << "  rv2 = #{receiver}"
        lines << "  a02 = #{argument}" if argument
        lines << "  result2 = #{crystal_expression(entry, 'rv2', 'a02')}"
        lines << '  same = result.class.name == result2.class.name'
        lines << "  results << \"#{index}\\tOK\\t\#{result.class.name}\\t\#{mutated}\\t\#{same}\""
        lines << 'rescue ex : Exception'
        lines << "  results << \"#{index}\\tERR\\t\#{ex.class.name}\\tfalse\\ttrue\""
        lines << 'end'
      end
    end
  end
  lines << 'results.each { |row| puts row }'
  "#{lines.join("\n")}\n"
end)

define_method(:run_crystal_program, lambda do |program|
  crystal = ENV['CRYSTAL'] || 'crystal'
  Dir.mktmpdir('tartan-contracts') do |dir|
    path = File.join(dir, 'probe.cr')
    File.write(path, program)
    stdout, stderr, status = Open3.capture3(crystal, 'run', '--no-color', path)
    unless status.success?
      warn stderr
      raise "crystal run failed with exit #{status.exitstatus}"
    end
    stdout
  end
rescue Errno::ENOENT
  raise 'crystal binary not found (set CRYSTAL)'
end)

define_method(:check_crystal, lambda do |entries, label = 'crystal', report = true|
  failures = []
  counters = { calls: 0, successes: 0, raises: 0, mismatches: 0, mutations: 0, nondeterministic: 0 }
  output = run_crystal_program(crystal_program(entries))
  rows = output.lines.map(&:strip).reject(&:empty?)
  by_entry = Hash.new { |hash, key| hash[key] = [] }
  rows.each do |row|
    index, status, class_name, mutated, same = row.split("\t", 5)
    raise "unexpected crystal row #{row.inspect}" unless index && status && class_name && mutated && same

    by_entry[index.to_i] << [status, class_name, mutated == 'true', same == 'true']
  end
  entries.each_with_index do |entry, index|
    observations = by_entry[index]
    if observations.empty?
      failures << "#{key_for(entry)}: no observations"
      next
    end
    observations.each do |status, class_name, mutated, same|
      counters[:calls] += 1
      if status == 'ERR'
        counters[:raises] += 1
        next
      end
      counters[:successes] += 1
      if mutated
        counters[:mutations] += 1
        failures << "#{key_for(entry)}: mutated its input"
      end
      unless same
        counters[:nondeterministic] += 1
        failures << "#{key_for(entry)}: returned a different class on a repeated call"
      end
      expected = expected_crystal_prefixes(entry['return_type'])
      unless expected.any? { |prefix| class_name == prefix || class_name.start_with?(prefix) }
        counters[:mismatches] += 1
        failures << "#{key_for(entry)}: returned #{class_name}, expected #{expected.join(' or ')}"
      end
    end
    failures << "#{key_for(entry)}: every call raised" if observations.all? { |status, _, _, _| status == 'ERR' }
  end
  if report
    puts summary_line(label, entries, counters, failures)
    failures.each { |failure| warn "contracts: #{failure}" }
  end
  failures.empty?
end)

define_method(:bad_entry, lambda do
  {
    'receiver' => 'Int', 'method' => '+', 'arity' => 1, 'params' => ['Int'],
    'return_type' => 'String', 'purity' => 'pure', 'trust' => 'axiom_tcb'
  }
end)

define_method(:self_test, lambda do |_entries_ruby, entries_crystal, languages|
  ok = true
  if languages.include?('ruby')
    failures = []
    counters = { calls: 0, successes: 0, raises: 0, mismatches: 0, mutations: 0, nondeterministic: 0 }
    check_ruby_entry(bad_entry, counters, failures)
    if failures.empty?
      warn 'contracts: ruby self-test did not catch a wrong return type'
      ok = false
    else
      puts 'contracts: ruby self-test caught the wrong return type'
    end
  end
  if languages.include?('crystal')
    if check_crystal(entries_crystal + [bad_entry], 'crystal self-test', false)
      warn 'contracts: crystal self-test did not catch a wrong return type'
      ok = false
    else
      puts 'contracts: crystal self-test caught the wrong return type'
    end
  end
  ok
end)

define_method(:parse_options, lambda do |argv|
  options = { languages: %w[ruby crystal], self_test: false }
  index = 0
  while index < argv.length
    case argv[index]
    when '--language'
      value = argv[index + 1]
      raise OptionError, '--language requires ruby, crystal or all' if value.nil?

      options[:languages] = value == 'all' ? %w[ruby crystal] : [value]
      raise OptionError, "unknown language #{value}" unless %w[ruby crystal].include?(value) || value == 'all'

      index += 2
    when '--self-test'
      options[:self_test] = true
      index += 1
    when '-h', '--help'
      puts 'Usage: ruby scripts/check_contracts.rb [--language ruby|crystal|all] [--self-test]'
      exit 0
    else
      raise OptionError, "unknown option #{argv[index]}"
    end
  end
  options
end)

class OptionError < StandardError; end

begin
  options = parse_options(ARGV)
  entries_ruby = options[:languages].include?('ruby') ? load_entries(RUBY_CONTRACTS) : []
  entries_crystal = options[:languages].include?('crystal') ? load_entries(CRYSTAL_CONTRACTS) : []
  ok = true
  ok = self_test(entries_ruby, entries_crystal, options[:languages]) && ok if options[:self_test]
  ok = check_ruby(entries_ruby) && ok if options[:languages].include?('ruby') && !options[:self_test]
  ok = check_crystal(entries_crystal) && ok if options[:languages].include?('crystal') && !options[:self_test]
  exit(ok ? 0 : 1)
rescue OptionError, RuntimeError, JSON::ParserError => e
  warn "contracts: #{e.message}"
  exit 2
end
