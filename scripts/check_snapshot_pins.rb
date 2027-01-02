#!/usr/bin/env ruby
# frozen_string_literal: true

# Checks that the external project snapshots quoted in STEEP.md and TRUST.md
# still match their pinned commits and versions, and optionally re-measures
# their dated numbers when the pinned trees exist locally.
#
# The projects (docscribe, arfi) are private working trees and are not fetched
# into CI. --check verifies that every pinned commit and version appears in
# each document that cites the snapshot, and, when the tree is present on this
# machine, that its HEAD still matches the pinned commit. --measure also runs
# the pinned TARTAN coverage and Steep checks against a local tree at its
# pinned commit and compares the counts, ratios, cutoff breakdowns and Steep
# diagnostics with the summaries in snapshot_pins.json; a missing tree is
# skipped with a message, so the mode stays optional and local. Exit codes:
# 0 pins match, 1 drift, 2 setup error.

require 'json'
require 'open3'

ROOT = File.expand_path('..', __dir__)
PINS = File.expand_path('snapshot_pins.json', __dir__)
TARTAN_BIN = ENV.fetch('TARTAN_BIN', File.join(ROOT, 'bin', 'tartan'))
SCHEMA_VERSION = 1

def main(argv)
  options = { check: false, measure: false, self_test: false, json: false }
  argv.each do |argument|
    case argument
    when '--check' then options[:check] = true
    when '--measure' then options[:measure] = true
    when '--self-test' then options[:self_test] = true
    when '--json' then options[:json] = true
    when '-h', '--help'
      puts 'usage: ruby scripts/check_snapshot_pins.rb [--check] [--measure] [--json] [--self-test]'
      return 0
    else
      warn "snapshot_pins: unknown option #{argument}"
      return 2
    end
  end
  return self_test if options[:self_test]

  options[:measure] ? measure(options) : check(options)
end

def self_test
  Dir.mktmpdir('snapshot-pins-self-test') do |dir|
    pins = File.join(dir, 'pins.json')
    doc = File.join(dir, 'DOC.md')
    File.write(doc, "Measured on project abc1234, version 1.2.3.\n")
    write_pins(pins, [{ 'name' => 'demo', 'path' => File.join(dir, 'missing'), 'commit' => 'abc1234',
                        'version' => '1.2.3', 'docs' => ['DOC.md'] }])
    problems = pin_problems(pins, dir, dir)
    raise "clean pins reported #{problems.inspect}" unless problems.empty?

    File.write(doc, "Measured on project abc9999, version 1.2.3.\n")
    problems = pin_problems(pins, dir, dir)
    raise 'missing commit in doc was not caught' unless problems.any? { |line| line.include?('abc1234') }

    File.write(doc, "Measured on project abc1234, version 1.2.3.\n")
    repo = File.join(dir, 'repo')
    run!('git', 'init', '-q', repo)
    File.write(File.join(repo, 'file.txt'), "one\n")
    run!('git', '-C', repo, 'add', 'file.txt')
    run!('git', '-C', repo, '-c', 'user.email=t@example.com', '-c', 'user.name=t', 'commit', '-q', '-m', 'one')
    head = run!('git', '-C', repo, 'rev-parse', '--short', 'HEAD').strip
    write_pins(pins, [{ 'name' => 'demo', 'path' => repo, 'commit' => head, 'version' => '1.2.3',
                        'docs' => ['DOC.md'] }])
    File.write(doc, "Measured on project #{head}, version 1.2.3.\n")
    raise 'matching tree reported drift' unless pin_problems(pins, dir, dir).empty?

    File.write(File.join(repo, 'file.txt'), "two\n")
    run!('git', '-C', repo, 'add', 'file.txt')
    run!('git', '-C', repo, '-c', 'user.email=t@example.com', '-c', 'user.name=t', 'commit', '-q', '-m', 'two')
    moved = pin_problems(pins, dir, dir)
    raise 'moved tree was not caught' unless moved.any? { |line| line.include?('HEAD') }

    moved_pin = { 'name' => 'demo', 'path' => repo, 'commit' => head, 'measure' => { 'tartan' => [] } }
    skipped = measure_pin(moved_pin, dir)
    unless skipped[:status] == :skipped && skipped[:reason].include?('does not match')
      raise "moved tree should skip measurement: #{skipped.inspect}"
    end

    missing_pin = { 'name' => 'demo', 'path' => File.join(dir, 'missing'), 'commit' => 'abc1234', 'measure' => {} }
    skipped = measure_pin(missing_pin, dir)
    unless skipped[:status] == :skipped && skipped[:reason].include?('no local tree')
      raise "missing tree should skip measurement: #{skipped.inspect}"
    end

    expected = {
      'tartan' => { 'with_declarations' => { 'proven' => 401, 'cutoff' => 966 } },
      'steep' => { 'strict' => { 'problems' => 373, 'diagnostics' => { 'ArgumentTypeMismatch' => 342 } } }
    }
    actual = deep_copy(expected)
    raise 'matching measurements reported drift' unless measurement_problems('demo', expected, actual).empty?

    actual['tartan']['with_declarations']['proven'] = 400
    problems = measurement_problems('demo', expected, actual)
    unless problems.any? { |line| line.include?('proven changed from 401 to 400') }
      raise "measurement drift not caught: #{problems.inspect}"
    end

    actual = deep_copy(expected)
    actual['tartan']['with_declarations']['extra'] = 1
    problems = measurement_problems('demo', expected, actual)
    raise 'unpinned measurement was not caught' unless problems.any? { |line| line.include?('is not pinned') }

    pin = {
      'name' => 'demo',
      'measure' => {
        'tartan' => [{ 'name' => 'without_declarations', 'summary' => { 'proven' => 1 } }],
        'steep' => [{ 'name' => 'strict', 'raise' => ['ArgumentTypeMismatch'], 'problems' => 1 }]
      }
    }
    extracted = expected_measurements(pin)
    unless extracted['steep']['strict'] == { 'problems' => 1 }
      raise "expected measurements kept run config: #{extracted.inspect}"
    end

    clean = parse_steep_output("No type error detected.\n")
    unless clean == { 'problems' => 0, 'files' => 0, 'diagnostics' => {} }
      raise "clean steep output parsed as #{clean.inspect}"
    end

    strict = parse_steep_output("x\nDiagnostic ID: Ruby::ArgumentTypeMismatch\n" \
                                "Diagnostic ID: Ruby::MethodBodyTypeMismatch\nDetected 2 problems from 1 files\n")
    unless strict && strict['problems'] == 2 && strict['files'] == 1 &&
           strict['diagnostics'] == { 'ArgumentTypeMismatch' => 1, 'MethodBodyTypeMismatch' => 1 }
      raise "strict steep output parsed as #{strict.inspect}"
    end
    raise 'unrecognized steep output should not parse' unless parse_steep_output('boom').nil?

    coverage = parse_coverage_document('{"schema_version":4,"summary":{"total_methods":3,"proven":2}}')
    raise "coverage parser lost summary: #{coverage.inspect}" unless coverage && coverage['summary']['proven'] == 2
    raise 'invalid coverage JSON should not parse' unless parse_coverage_document('not json').nil?
  end
  puts 'snapshot_pins self-test: document pins, tree HEAD and measurement cases passed'
  0
end

def deep_copy(value)
  JSON.parse(JSON.generate(value))
end

def measure(options)
  document = read_pins_document
  return 2 unless document

  problems = pin_problems_from(document, ROOT, Dir.home)
  measurements = {}
  skipped = []
  begin
    document['snapshots'].each do |pin|
      name = pin['name'].to_s
      result = measure_pin(pin, Dir.home)
      if result[:status] == :skipped
        skipped << { name: name, reason: result[:reason] }
      else
        measurements[name] = result[:values]
        problems.concat(measurement_problems(name, expected_measurements(pin), result[:values]))
      end
    end
  rescue StandardError => error
    warn "snapshot_pins: #{error.message}"
    return 2
  end
  report_measurements(document, measurements, skipped, problems, options)
  problems.empty? ? 0 : 1
end

def check(options)
  document = read_pins_document
  return 2 unless document

  problems = pin_problems_from(document, ROOT, Dir.home)
  if options[:json]
    puts JSON.pretty_generate({ 'pins' => document['snapshots'].map { |pin| pin['name'] }, 'problems' => problems })
  elsif problems.empty?
    puts "snapshot_pins: #{document['snapshots'].size} snapshot pins match"
  else
    problems.each { |problem| warn "snapshot_pins: #{problem}" }
  end
  problems.empty? ? 0 : 1
end

def read_pins_document
  document = JSON.parse(File.read(PINS))
  return document if valid_pins_document?(document)

  warn "snapshot_pins: #{PINS} is not a schema_version #{SCHEMA_VERSION} pin file"
  nil
rescue StandardError => error
  warn "snapshot_pins: cannot read #{PINS}: #{error.message}"
  nil
end

def valid_pins_document?(document)
  document.is_a?(Hash) && document['schema_version'] == SCHEMA_VERSION && document['snapshots'].is_a?(Array)
end

def pin_problems(pins, root, home)
  pin_problems_from(JSON.parse(File.read(pins)), root, home)
end

def pin_problems_from(document, root, home)
  problems = []
  document['snapshots'].each do |pin|
    name = pin['name'].to_s
    commit = pin['commit'].to_s
    version = pin['version'].to_s
    problems << "#{name}: missing commit or version" if commit.empty? || version.empty?
    Array(pin['docs']).each do |doc|
      path = File.expand_path(doc, root)
      unless File.file?(path)
        problems << "#{name}: document #{doc} is missing"
        next
      end
      text = File.read(path)
      problems << "#{name}: #{doc} does not mention commit #{commit}" unless text.include?(commit)
      problems << "#{name}: #{doc} does not mention version #{version}" unless text.include?(version)
    end
    problems.concat(tree_problems(pin, home))
  end
  problems
end

def tree_problems(pin, home)
  raw_path = pin['path'].to_s
  return [] if raw_path.empty?

  path = expand_pin_path(raw_path, home)
  return [] unless Dir.exist?(path)

  head, error = tree_head(path)
  return ["#{pin['name']}: cannot read HEAD of #{path}: #{error}"] if head.nil?

  commit = pin['commit'].to_s
  return [] if head.start_with?(commit) || commit.start_with?(head)

  ["#{pin['name']}: #{path} HEAD is #{head}, pinned at #{commit}"]
end

def measure_pin(pin, home)
  raw_path = pin['path'].to_s
  return { status: :skipped, reason: 'no local tree path' } if raw_path.empty?

  path = expand_pin_path(raw_path, home)
  return { status: :skipped, reason: "no local tree at #{path}" } unless Dir.exist?(path)

  commit = pin['commit'].to_s
  return { status: :skipped, reason: 'missing pinned commit' } if commit.empty?

  head, error = tree_head(path)
  return { status: :skipped, reason: "cannot read HEAD of #{path}: #{error}" } if head.nil?
  unless head.start_with?(commit) || commit.start_with?(head)
    return { status: :skipped, reason: "HEAD #{head} does not match pinned #{commit}" }
  end

  config = pin['measure']
  return { status: :skipped, reason: 'no measurements pinned' } unless config.is_a?(Hash) && !config.empty?

  { status: :measured, values: measure_tree(path, config) }
end

def tree_head(path)
  head, error, status = Open3.capture3('git', '-C', path, 'rev-parse', '--short', 'HEAD')
  return [nil, error.strip] unless status.success?

  [head.strip, nil]
end

def expand_pin_path(raw_path, home)
  raw_path.start_with?('~') ? File.expand_path(raw_path.sub('~', home)) : File.expand_path(raw_path)
end

def measure_tree(path, config)
  values = {}
  tartan = config['tartan']
  values['tartan'] = measure_tartan(path, tartan) if tartan.is_a?(Array) && !tartan.empty?
  steep = config['steep']
  values['steep'] = measure_steep(path, steep) if steep.is_a?(Array) && !steep.empty?
  values
end

def expected_measurements(pin)
  config = pin['measure']
  expected = {}
  tartan = config['tartan']
  expected['tartan'] = tartan.to_h { |run| [run['name'].to_s, run['summary']] } if tartan.is_a?(Array)
  steep = config['steep']
  if steep.is_a?(Array)
    expected['steep'] = steep.to_h do |run|
      [run['name'].to_s, run.except('name', 'raise')]
    end
  end
  expected
end

def measure_tartan(path, runs)
  binary = tartan_binary
  values = {}
  Dir.mktmpdir('snapshot-pins-measure') do |dir|
    runs.each do |run|
      name = run['name'].to_s
      lib = File.join(path, run['lib'] || 'lib')
      decl = nil
      if run['declarations']
        sig = File.join(path, run['declarations'])
        decl = File.join(dir, "#{name}.json")
        convert_declarations(binary, sig, decl)
      end
      values[name] = coverage_summary(binary, lib, decl)
    end
  end
  values
end

def tartan_binary
  raise "tartan binary not found at #{TARTAN_BIN}; build it or set TARTAN_BIN" unless File.executable?(TARTAN_BIN)

  TARTAN_BIN
end

def convert_declarations(binary, sig, decl)
  _, error, status = Open3.capture3(binary, 'declarations', '-o', decl, sig)
  return if [0, 1].include?(status.exitstatus) && File.file?(decl)

  message = "declarations failed for #{sig} (exit #{status.exitstatus})"
  detail = error.lines.first&.strip
  message += ": #{detail}" if detail
  raise message
end

def coverage_summary(binary, lib, decl)
  args = [binary, 'coverage', '--format', 'json']
  args.push('--declarations', decl) if decl
  args << lib
  output, error, status = Open3.capture3(*args)
  unless status.success?
    message = "coverage failed for #{lib} (exit #{status.exitstatus})"
    detail = error.lines.first&.strip
    message += ": #{detail}" if detail
    raise message
  end
  document = parse_coverage_document(output)
  summary = document && document['summary']
  raise "coverage for #{lib} produced no summary" unless summary.is_a?(Hash)

  summary
end

def parse_coverage_document(output)
  text = output.to_s
  start = text.index('{')
  return nil unless start

  parsed = JSON.parse(text[start..])
  return nil unless parsed.is_a?(Hash) && parsed['summary'].is_a?(Hash)

  parsed
rescue JSON::ParserError
  nil
end

def measure_steep(path, runs)
  runs.to_h { |run| [run['name'].to_s, steep_result(path, Array(run['raise']), run['name'].to_s)] }
end

def steep_result(path, raised, name)
  steepfile = nil
  if raised.empty?
    args = ['bundle', 'exec', 'steep', 'check', '--log-level=fatal']
  else
    steepfile = write_strict_steepfile(path, raised, name)
    args = ['bundle', 'exec', 'steep', 'check', "--steepfile=#{File.basename(steepfile)}", '--log-level=fatal']
  end
  output, error, status = run_steep(path, args)
  unless [0, 1].include?(status.exitstatus)
    message = "steep check failed in #{path} (exit #{status.exitstatus})"
    detail = error.lines.first&.strip
    message += ": #{detail}" if detail
    raise message
  end
  parsed = parse_steep_output("#{output}\n#{error}")
  raise "steep check in #{path} produced unrecognized output" unless parsed

  parsed
ensure
  File.delete(steepfile) if steepfile && File.file?(steepfile)
end

def run_steep(path, args)
  # The project's .ruby-version and Gemfile choose its Ruby and Steep, not the
  # caller's rbenv or Bundler environment.
  env = { 'RBENV_VERSION' => nil, 'RBENV_DIR' => nil, 'BUNDLE_GEMFILE' => nil }
  Open3.capture3(env, *args, chdir: path)
rescue Errno::ENOENT => error
  raise "cannot run #{args.first} in #{path}: #{error.message}"
end

def write_strict_steepfile(path, raised, name)
  source = File.join(path, 'Steepfile')
  raise "no Steepfile in #{path}" unless File.file?(source)

  text = File.read(source)
  raised.each do |diagnostic|
    pattern = /(hash\[Steep::Diagnostic::Ruby::#{Regexp.escape(diagnostic)}\]\s*=\s*):(?:information|error)/
    raise "Steepfile in #{path} has no #{diagnostic} severity entry" unless text.match?(pattern)

    text = text.sub(pattern, '\1:error')
  end
  target = File.join(path, ".snapshot_pins_steep_#{Process.pid}_#{name}.rb")
  File.write(target, text)
  target
end

def parse_steep_output(text)
  return { 'problems' => 0, 'files' => 0, 'diagnostics' => {} } if text.include?('No type error detected')

  match = text.match(/Detected (\d+) problems? from (\d+) files?/)
  return nil unless match

  diagnostics = Hash.new(0)
  text.scan(/Diagnostic ID: Ruby::(\w+)/) { |capture| diagnostics[capture.first] += 1 }
  { 'problems' => match[1].to_i, 'files' => match[2].to_i, 'diagnostics' => diagnostics.sort.to_h }
end

def measurement_problems(name, expected, actual)
  problems = []
  diff_measurements(name, expected, actual, problems)
  problems
end

def diff_measurements(label, expected, actual, problems)
  if expected.is_a?(Hash) && actual.is_a?(Hash)
    (expected.keys | actual.keys).sort.each do |key|
      path = "#{label}.#{key}"
      if !expected.key?(key)
        problems << "#{path}: measured #{actual[key].inspect} is not pinned"
      elsif !actual.key?(key)
        problems << "#{path}: pinned #{expected[key].inspect} was not measured"
      else
        diff_measurements(path, expected[key], actual[key], problems)
      end
    end
  elsif expected != actual
    problems << "#{label} changed from #{expected.inspect} to #{actual.inspect}"
  end
end

def report_measurements(document, measurements, skipped, problems, options)
  if options[:json]
    payload = {
      'pins' => document['snapshots'].map { |pin| pin['name'] },
      'measurements' => measurements,
      'skipped' => skipped.to_h { |entry| [entry[:name], entry[:reason]] },
      'problems' => problems
    }
    puts JSON.pretty_generate(payload)
    return
  end
  skipped.each { |entry| puts "snapshot_pins: #{entry[:name]}: skipped measurement (#{entry[:reason]})" }
  measurements.each do |name, values|
    count = values.values.sum { |group| group.is_a?(Hash) ? group.size : 0 }
    puts "snapshot_pins: #{name}: measured #{count} checks"
  end
  if problems.empty?
    puts "snapshot_pins: #{measurements.size} snapshots measured, #{skipped.size} skipped"
  else
    problems.each { |problem| warn "snapshot_pins: #{problem}" }
  end
end

def write_pins(path, snapshots)
  File.write(path, "#{JSON.pretty_generate({ 'schema_version' => SCHEMA_VERSION, 'snapshots' => snapshots })}\n")
end

def run!(*args)
  output, error, status = Open3.capture3(*args)
  raise "#{args.join(' ')} failed: #{error.strip}" unless status.success?

  output
end

require 'tmpdir'

exit main(ARGV)
