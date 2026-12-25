#!/usr/bin/env ruby
# frozen_string_literal: true

# Compares TARTAN's proven primitive types with what CRuby actually returns.
#
# Runs against a pinned CRuby source tree (fetched into a cache, never committed):
# a small selection of Ruby files under lib/ is verified with `tartan coverage`,
# every proven method whose parameters and return type are primitives is called
# with values generated from those types, and the observed result class is
# compared with the proven one.
#
#   ruby scripts/check_cruby_corpus.rb --fetch            # download the pinned tag
#   ruby scripts/check_cruby_corpus.rb                    # run on the cached tree
#   ruby scripts/check_cruby_corpus.rb --check            # compare with the baseline
#   ruby scripts/check_cruby_corpus.rb --self-test        # expect a caught disagreement

require 'json'
require 'open3'
require 'fileutils'
require 'tmpdir'

TAG = 'v4.0.3'
TARTAN_BIN = ENV.fetch('TARTAN_BIN', File.expand_path('../bin/tartan', __dir__))
CACHE_DIR = ENV.fetch('TARTAN_CRUBY_CACHE', File.join(Dir.home, '.cache', 'tartan', 'cruby'))
BASELINE = File.expand_path('cruby_corpus.txt', __dir__)
HELD_VERDICTS = File.expand_path('held_verdicts.txt', __dir__)
KNOWN_HOLES = File.expand_path('known_holes.txt', __dir__)
UNSUPPORTED_REASONS = %w[return_type parameter inputs load raised].freeze

# A proven type and the class CRuby has to return for it.
EXPECTED_CLASSES = {
  'int' => %w[Integer],
  'float' => %w[Float],
  'string' => %w[String],
  'bool' => %w[TrueClass FalseClass],
  'nil' => %w[NilClass],
  'symbol' => %w[Symbol]
}.freeze

# Values handed to a parameter of a primitive type.
INPUTS = {
  'int' => [1, 2, -1],
  'float' => [0.0, 1.5],
  'string' => ['text', ''],
  'bool' => [true, false],
  'nil' => [nil],
  'symbol' => [:example]
}.freeze

DRIVER = <<~RUBY
  require "json"
  relative, owner, name, class_method, args_json, mutate, root = ARGV
  args = JSON.parse(args_json)

  $LOAD_PATH.unshift(File.join(root, "lib")) unless root.to_s.empty?
  require relative

  constant = owner.to_s.empty? ? nil : Object.const_get(owner)
  receiver =
    if constant.nil?
      Object.new
    elsif class_method
      constant
    elsif constant.is_a?(Class)
      constant.new
    else
      Class.new { include constant }.new
    end

  receiver.define_singleton_method(name.to_sym) { |*_args| Object.new } if mutate == "1"

  begin
    result = receiver.__send__(name.to_sym, *args)
    puts JSON.generate({ "ok" => true, "class" => result.class.name, "inspect" => result.inspect[0, 80] })
  rescue StandardError => error
    puts JSON.generate({ "ok" => false, "error" => error.class.name, "message" => error.message.to_s[0, 80] })
  end
RUBY

def main(argv)
  options = {
    limit: 120, max_bytes: 12_000, json: false, check: false, self_test: false,
    fetch: false, mutate: false, write: false, write_verdicts: false
  }
  root = nil
  argv = argv.dup
  until argv.empty?
    flag = argv.shift
    case flag
    when '--fetch' then options[:fetch] = true
    when '--json' then options[:json] = true
    when '--check' then options[:check] = true
    when '--write-baseline' then options[:write] = true
    when '--write-verdicts' then options[:write_verdicts] = true
    when '--self-test' then options[:self_test] = true
    when '--mutate' then options[:mutate] = true
    when '--limit' then options[:limit] = Integer(argv.shift.to_s, exception: false) || 120
    when '--max-bytes' then options[:max_bytes] = Integer(argv.shift.to_s, exception: false) || 12_000
    when '--corpus' then root = argv.shift
    when '-h', '--help'
      puts 'usage: check_cruby_corpus.rb [--fetch] [--corpus DIR] [--limit N] [--max-bytes N] [--check] ' \
           '[--write-baseline] [--write-verdicts] [--self-test] [--json]'
      return 0
    else
      warn "cruby_corpus: unknown option #{flag}"
      return 2
    end
  end

  unless File.executable?(TARTAN_BIN)
    warn "cruby_corpus: tartan binary not found at #{TARTAN_BIN}"
    return 2
  end

  root ||= options[:fetch] ? fetch_corpus(TAG) : File.join(CACHE_DIR, "ruby-#{TAG.delete_prefix('v')}")
  unless Dir.exist?(File.join(root, 'lib'))
    warn "cruby_corpus: no CRuby tree at #{root}; pass --fetch to download #{TAG}"
    return 2
  end

  files = corpus_files(root, options[:limit], options[:max_bytes])
  results = run(files, root, options[:mutate] || options[:self_test])

  if options[:self_test]
    if results[:disagreement].empty?
      warn 'cruby_corpus self-test: the harness did not catch the injected mutation'
      return 1
    end

    begin
      self_test_registries
    rescue RuntimeError => error
      warn "cruby_corpus self-test: #{error.message}"
      return 1
    end

    puts "cruby_corpus self-test: disagreement caught (#{results[:disagreement].first})"
    puts 'cruby_corpus self-test: held verdicts and known holes caught their mutations'
    return 0
  end

  if options[:write]
    puts "cruby_corpus: wrote #{write_baseline(results)}"
    return 0
  end

  if options[:write_verdicts]
    path = write_held(results[:verdicts])
    proven = results[:verdicts].count { |_key, verdict| verdict == 'proven' }
    puts "cruby_corpus: wrote #{path} (#{proven} proven)"
    return 0
  end

  if options[:json]
    puts JSON.pretty_generate(
      tag: TAG, files: files.size, methods: results[:methods], proven: results[:proven],
      agreement: results[:agreement].size,
      disagreement: results[:disagreement].size, unsupported: results[:unsupported].size,
      disagreements: results[:disagreement], unsupported_methods: results[:unsupported].first(20)
    )
  else
    puts "cruby_corpus: tag=#{TAG} files=#{files.size} agreement=#{results[:agreement].size} " \
         "disagreement=#{results[:disagreement].size} unsupported=#{results[:unsupported].size}"
    results[:disagreement].each { |line| puts "  disagreement: #{line}" }
  end

  return 1 unless results[:disagreement].empty?
  return 0 unless options[:check]

  problems = compare(results)
  problems.each { |problem| warn "cruby_corpus: #{problem}" }
  problems.empty? ? 0 : 1
end

def fetch_corpus(tag)
  root = File.join(CACHE_DIR, "ruby-#{tag.delete_prefix('v')}")
  return root if Dir.exist?(File.join(root, 'lib'))

  FileUtils.mkdir_p(CACHE_DIR)
  warn "cruby_corpus: fetching ruby #{tag} into #{root}"
  Dir.mktmpdir('tartan-cruby-fetch') do |dir|
    tarball = File.join(dir, 'ruby.tar.gz')
    url = "https://codeload.github.com/ruby/ruby/tar.gz/refs/tags/#{tag}"
    _, error, status = Open3.capture3('curl', '-fsSL', '-o', tarball, url)
    raise "cruby_corpus: cannot download #{url}: #{error.strip}" unless status.success?

    _, error, status = Open3.capture3('tar', '-xzf', tarball, '-C', dir)
    raise "cruby_corpus: cannot unpack #{tarball}: #{error.strip}" unless status.success?

    unpacked = Dir.children(dir).find { |entry| entry.start_with?('ruby-') }
    raise 'cruby_corpus: the archive has no ruby-* directory' unless unpacked

    FileUtils.mv(File.join(dir, unpacked), root)
  end

  root
end

def corpus_files(root, limit, max_bytes)
  Dir.glob(File.join(root, 'lib', '**', '*.rb'))
     .select { |path| File.size(path) <= max_bytes }
     .sort
     .first(limit)
end

def run(files, root, mutate)
  report = coverage(root, files)
  results = {
    agreement: [], disagreement: [], unsupported: [],
    unsupported_reasons: Hash.new(0), verdicts: corpus_verdicts(report, root),
    methods: report.dig('summary', 'total_methods').to_i, proven: report.dig('summary', 'proven').to_i
  }
  candidates(report, root).each do |file, method|
    category, detail, reason = check_method(method, file, root, mutate)
    results[category] << "#{symbol_for(method)} (#{detail})"
    results[:unsupported_reasons][reason] += 1 if reason
  end
  results
end

def coverage(_root, files)
  stdout, error, = tartan(['coverage', *files, '--format', 'json'])
  start = stdout.index('{"schema_version"')
  raise "cruby_corpus: coverage produced no JSON: #{error.strip}" unless start

  JSON.parse(stdout[start..])
end

def corpus_verdicts(report, root)
  report['methods'].to_h do |entry|
    ["#{relative_path(entry['file'], root)}\t#{entry['symbol']}", verdict_token(entry)]
  end
end

def relative_path(path, root)
  File.expand_path(path).delete_prefix("#{File.expand_path(root)}/")
end

def verdict_token(entry)
  return entry['cutoff_reason'] if entry['cutoff_reason']

  entry['verdict']
end

def candidates(report, _root)
  proven = report['methods'].select { |entry| entry['verdict'] == 'proven' }
  proven.group_by { |entry| entry['file'] }.flat_map do |file, entries|
    index = ir_methods(file).to_h { |method| [symbol_for(method), method] }
    entries.map { |entry| (method = index[entry['symbol']]) ? [file, method] : nil }.compact
  end
end

def ir_methods(path)
  stdout, = tartan(['ir', path, '--format', 'json'])
  start = stdout.index('[{')
  return [] unless start

  JSON.parse(stdout[start..])
rescue JSON::ParserError
  []
end

def tartan(args)
  stdout, stderr, status = Open3.capture3(TARTAN_BIN, *args)
  [stdout, stderr, status.exitstatus]
end

def symbol_for(method)
  owner = method['owner'].to_s
  return method['name'] if owner.empty?

  method['class_method'] ? "#{owner}.#{method['name']}" : "#{owner}##{method['name']}"
end

def check_method(method, file, root, mutate)
  classes = expected_classes(method['return_type'])
  return [:unsupported, 'return type is not primitive', 'return_type'] unless classes

  params = method['params'] || []
  unless params.all? { |param| expected_classes(param['type']) }
    return [:unsupported, 'a parameter is not primitive', 'parameter']
  end

  grid = input_grid(params)
  return [:unsupported, 'no inputs for the parameter types', 'inputs'] if grid.empty?

  observations = grid.map { |values| observe(file, method, argument_inputs(values), root, mutate) }
  if observations.all? { |observation| observation['ok'] == false && observation['error'] == 'driver' }
    return [:unsupported, "the corpus file does not load: #{observations.first['message']}", 'load']
  end

  wrong = observations.find { |observation| observation['ok'] && !expected?(classes, observation) }
  if wrong
    detail = "claimed #{classes.join(' or ')}, returned #{wrong['class']} (#{wrong['inspect']})"
    return [:disagreement, detail, nil]
  end

  returned = observations.count { |observation| observation['ok'] }
  return [:unsupported, 'every call raised', 'raised'] if returned.zero?

  [:agreement, "#{classes.join(' or ')} over #{returned} returning inputs", nil]
end

# The classes CRuby may return for a proven type, or nil when it is not checkable.
def expected_classes(type)
  kind = primitive_result(type)
  return EXPECTED_CLASSES[kind] if EXPECTED_CLASSES.key?(kind)
  return nil unless kind == 'union'

  members = (type['members'] || []).map { |member| EXPECTED_CLASSES[primitive_result(member)] }
  members.all? ? members.flatten.uniq : nil
end

def input_grid(params)
  return [[]] if params.empty?

  grids = params.map { |param| inputs_for(param['type']) }
  grids.any?(&:empty?) ? [] : grids[0].product(*grids[1..]).first(3)
end

def inputs_for(type)
  kind = primitive_result(type)
  return INPUTS.fetch(kind) if INPUTS.key?(kind)
  return [] unless kind == 'union'

  (type['members'] || []).flat_map { |member| inputs_for(member) }
end

def primitive_result(type)
  type.is_a?(Hash) ? type['kind'] : nil
end

def argument_inputs(grid)
  grid.map(&:to_a)
end

def observe(path, method, args, root, mutate)
  driver = File.join(Dir.tmpdir, 'tartan-cruby-caller.rb')
  File.write(driver, DRIVER)
  relative = path.delete_suffix('.rb')
  command = [
    'ruby', '--disable-gems', driver, relative, method['owner'].to_s, method['name'].to_s,
    method['class_method'].to_s, args.to_json, mutate ? '1' : '0', root
  ]
  stdout, error, status = Open3.capture3(*command)
  return { 'ok' => false, 'error' => 'driver', 'message' => error.strip[0, 80] } unless status.success?

  JSON.parse(stdout)
rescue JSON::ParserError
  { 'ok' => false, 'error' => 'driver', 'message' => 'unparseable output' }
end

def expected?(classes, observation)
  observation['ok'] && classes.include?(observation['class'])
end

def self_test_registries
  lost = held_problems([['lib/a.rb', 'A#ok', 'proven']], {})
  raise 'held-verdict control did not catch a lost method' if lost.empty?

  closed = held_problems([['lib/a.rb', 'A#ok', 'cutoff.missing_contract']], { "lib/a.rb\tA#ok" => 'proven' })
  raise 'held-verdict control did not catch a closed cutoff' if closed.empty?

  holes = [['lib/a.rb', 'A#ok', 'cutoff.missing_contract']]
  closed_hole = hole_problems(holes, 1, { "lib/a.rb\tA#ok" => 'proven' })
  raise 'known-holes control did not catch a closed hole' if closed_hole.empty?

  wrong_count = hole_problems(holes, 0, { "lib/a.rb\tA#ok" => 'cutoff.missing_contract' })
  raise 'known-holes control did not catch a count mismatch' if wrong_count.empty?
end

def write_baseline(results)
  lines = [
    '# CRuby corpus agreement baseline for scripts/check_cruby_corpus.rb.',
    "# corpus_tag\t#{TAG}",
    "agreement\t#{results[:agreement].size}",
    "disagreement_max\t0",
    "unsupported\t#{results[:unsupported].size}"
  ]
  UNSUPPORTED_REASONS.each do |reason|
    lines << "unsupported_#{reason}\t#{results[:unsupported_reasons][reason]}"
  end
  File.write(BASELINE, "#{lines.join("\n")}\n")
  BASELINE
end

def write_held(verdicts)
  lines = [
    '# Verdicts held by scripts/check_cruby_corpus.rb for the pinned corpus.',
    '# A row is relative file, symbol, verdict. Proven rows may not be lost.',
    "# corpus_tag\t#{TAG}"
  ]
  verdicts.select { |_key, verdict| verdict == 'proven' }.sort.each do |key, verdict|
    lines << "#{key}\t#{verdict}"
  end
  File.write(HELD_VERDICTS, "#{lines.join("\n")}\n")
  HELD_VERDICTS
end

def compare(results)
  baseline = read_baseline
  return ["cruby_corpus: no baseline at #{BASELINE}; run --write-baseline"] if baseline.empty?

  problems = []
  if baseline.key?('agreement') && results[:agreement].size < baseline['agreement']
    problems << "agreement fell from #{baseline['agreement']} to #{results[:agreement].size}"
  end
  if baseline.key?('unsupported') && results[:unsupported].size != baseline['unsupported']
    problems << "unsupported changed from #{baseline['unsupported']} to #{results[:unsupported].size}"
  end
  UNSUPPORTED_REASONS.each do |reason|
    key = "unsupported_#{reason}"
    next unless baseline.key?(key)

    actual = results[:unsupported_reasons][reason]
    problems << "unsupported_#{reason} changed from #{baseline[key]} to #{actual}" if actual != baseline[key]
  end
  allowed = baseline.fetch('disagreement_max', 0)
  if results[:disagreement].size > allowed
    problems << "#{results[:disagreement].size} disagreements, at most #{allowed} allowed"
  end
  problems.concat(registry_problems(results[:verdicts]))
  problems
end

def registry_problems(verdicts)
  problems = []
  problems << "no held verdict registry at #{HELD_VERDICTS}" unless File.exist?(HELD_VERDICTS)
  problems << "no known holes registry at #{KNOWN_HOLES}" unless File.exist?(KNOWN_HOLES)
  held = read_rows(HELD_VERDICTS)
  holes = read_rows(KNOWN_HOLES)
  problems.concat(held_problems(held, verdicts))
  problems.concat(hole_problems(holes, read_hole_count(KNOWN_HOLES, holes), verdicts))
  problems
end

def read_rows(path)
  return [] unless File.exist?(path)

  File.readlines(path, chomp: true).each_with_object([]) do |line, rows|
    next if line.empty? || line.start_with?('#')

    cells = line.split("\t")
    rows << cells if cells.size >= 3
  end
end

def read_hole_count(path, rows)
  return rows.size unless File.exist?(path)

  line = File.readlines(path, chomp: true).find { |text| text.start_with?("holes\t") }
  value = line&.split("\t")&.last
  Integer(value.to_s, exception: false) || rows.size
end

def read_baseline
  return {} unless File.exist?(BASELINE)

  File.readlines(BASELINE, chomp: true).each_with_object({}) do |line, rows|
    next if line.empty? || line.start_with?('#')

    name, value = line.split("\t")
    rows[name] = value.to_i if name && value
  end
end

def held_problems(rows, verdicts)
  rows.each_with_object([]) do |(file, symbol, expected), problems|
    actual = verdicts["#{file}\t#{symbol}"]
    if actual.nil?
      problems << "held method #{symbol} in #{file} is not in the corpus result"
    elsif actual != expected
      problems << "held method #{symbol} in #{file} is #{actual}, the file says #{expected}"
    end
  end
end

def hole_problems(rows, count, verdicts)
  problems = []
  problems << "known_holes says #{count} holes but lists #{rows.size}" if count != rows.size
  rows.each do |file, symbol, expected|
    actual = verdicts["#{file}\t#{symbol}"]
    if actual.nil?
      problems << "known hole #{symbol} in #{file} is not in the corpus result"
    elsif actual == 'proven'
      problems << "known hole #{symbol} in #{file} is proven; remove the row"
    elsif actual != expected
      problems << "known hole #{symbol} in #{file} is #{actual}, the file says #{expected}"
    end
  end
  problems
end

exit(main(ARGV))
