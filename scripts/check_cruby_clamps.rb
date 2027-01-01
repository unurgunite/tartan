#!/usr/bin/env ruby
# frozen_string_literal: true

# Checks the CRuby length-clamp sweep in CRUBY-CLAMPS.md against a pinned tree.
#
# Runs `tartan c-verify` over every top-level .c file of a pinned CRuby source
# tree (fetched into a cache, never committed) and compares the recognised
# obligations and verdicts with scripts/cruby_clamps.json. --check fails on a
# new refuted obligation, a new cutoff, or any drift in the recorded
# counts; --write-baseline refreshes the baseline; --self-test exercises the
# comparison and parsing without tartan or Lean. Exit codes: 0 baseline met,
# 1 drift or refuted/cutoff obligation, 2 setup error.

require 'etc'
require 'fileutils'
require 'json'
require 'open3'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
TAG = 'v4.1.0'
TARTAN_BIN = ENV.fetch('TARTAN_BIN', File.join(ROOT, 'bin', 'tartan'))
CACHE_DIR = ENV.fetch('TARTAN_CRUBY_CACHE', File.join(Dir.home, '.cache', 'tartan', 'cruby'))
BASELINE = File.expand_path('cruby_clamps.json', __dir__)
SCHEMA_VERSION = 1
JOBS = ENV.fetch('TARTAN_JOBS', Etc.nprocessors.to_s).to_i.clamp(1, 8)

def main(argv)
  options = { check: false, write: false, fetch: false, self_test: false, tree: nil, json: false }
  index = 0
  while index < argv.size
    argument = argv[index]
    case argument
    when '--check' then options[:check] = true
    when '--write-baseline' then options[:write] = true
    when '--fetch' then options[:fetch] = true
    when '--self-test' then options[:self_test] = true
    when '--json' then options[:json] = true
    when '--tree'
      index += 1
      options[:tree] = argv[index]
    when '-h', '--help'
      puts 'usage: ruby scripts/check_cruby_clamps.rb [--check | --write-baseline] [--fetch] ' \
           '[--tree DIR] [--json] [--self-test]'
      return 0
    else
      warn "cruby_clamps: unknown option #{argument}"
      return 2
    end
    index += 1
  end
  return self_test if options[:self_test]

  run(options)
end

def self_test
  base = {
    'schema_version' => SCHEMA_VERSION,
    'tag' => TAG,
    'files_total' => 3,
    'files_parsed' => 2,
    'files_with_obligations' => 1,
    'obligations' => [
      { 'file' => 'array.c', 'line' => 4631, 'function' => 'clamp_one', 'shape' => 'subtractive',
        'verdict' => 'proven' }
    ],
    'counts' => { 'proven' => 1, 'refuted' => 0, 'cutoff' => 0 }
  }
  raise 'clean sweep rejected' unless problems_for(base, base.dup).empty?

  refuted = deep_copy(base)
  refuted['obligations'] = refuted['obligations'] + [
    { 'file' => 'array.c', 'function' => 'clamp_two', 'shape' => 'additive', 'verdict' => 'refuted' }
  ]
  refuted['counts'] = { 'proven' => 1, 'refuted' => 1, 'cutoff' => 0 }
  problems = problems_for(base, refuted)
  raise "new refuted obligation not caught: #{problems.inspect}" unless problems.any? do |line|
    line.include?('refuted')
  end

  cutoff = deep_copy(base)
  cutoff['obligations'] = cutoff['obligations'] + [
    { 'file' => 'string.c', 'function' => 'clamp_three', 'shape' => 'additive', 'verdict' => 'cutoff' }
  ]
  cutoff['counts'] = { 'proven' => 1, 'refuted' => 0, 'cutoff' => 1 }
  problems = problems_for(base, cutoff)
  raise "new cutoff not caught: #{problems.inspect}" unless problems.any? { |line| line.include?('cutoff') }

  raise 'baselined refuted obligation rejected' unless problems_for(refuted, deep_copy(refuted)).empty?
  raise 'baselined cutoff rejected' unless problems_for(cutoff, deep_copy(cutoff)).empty?

  drift = deep_copy(base)
  drift['files_parsed'] = 1
  problems = problems_for(base, drift)
  raise "count drift not caught: #{problems.inspect}" unless problems.any? { |line| line.include?('files_parsed') }

  removed = deep_copy(base)
  removed['obligations'] = []
  removed['counts'] = { 'proven' => 0, 'refuted' => 0, 'cutoff' => 0 }
  problems = problems_for(base, removed)
  raise "dropped obligation not caught: #{problems.inspect}" unless problems.any? { |line| line.include?('missing') }

  shifted = deep_copy(base)
  shifted['obligations'].first['line'] = 4700
  problems = problems_for(base, shifted)
  raise "line shift not caught: #{problems.inspect}" unless problems.any? { |line| line.include?('4700') }

  message_drift = deep_copy(base)
  message_drift['parse_errors'] = [{ 'file' => 'array.c', 'message' => 'different compiler error' }]
  base_with_error = deep_copy(base)
  base_with_error['parse_errors'] = [{ 'file' => 'array.c', 'message' => 'first compiler error' }]
  problems = problems_for(base_with_error, message_drift)
  raise "parse error message drift not caught: #{problems.inspect}" unless problems.any? do |line|
    line.include?('different compiler error')
  end

  results = parse_results(
    '{"version":1,"results":[{"file":"/tmp/array.c","line":4631,"column":5,' \
    '"function":"ary_slice_bang_by_rb_ary_splice","shape":"subtractive","verdict":"proven"}]}'
  )
  raise "parse_results lost the result: #{results.inspect}" unless results.size == 1
  raise 'parse_results lost the verdict' unless results.first['verdict'] == 'proven'

  raise 'invalid JSON should not parse' unless parse_results('not json').nil?

  Dir.mktmpdir('tartan-cruby-clamps-config') do |tree|
    configure = File.join(tree, 'configure')
    File.write(configure, "#!/bin/sh\nmkdir -p .ext/include/test/ruby\n: > .ext/include/test/ruby/config.h\n")
    File.chmod(0o755, configure)
    include_dir = ensure_config(tree)
    expected = File.join(tree, '.ext', 'include', 'test')
    raise "configured include dir wrong: #{include_dir.inspect}" unless include_dir == expected
  end

  puts 'cruby_clamps self-test: comparison, drift and parser cases passed'
  0
end

def deep_copy(value)
  JSON.parse(JSON.generate(value))
end

def run(options)
  unless File.executable?(TARTAN_BIN)
    warn "cruby_clamps: tartan binary not found at #{TARTAN_BIN}"
    return 2
  end
  clang = choose_clang
  unless clang
    warn 'cruby_clamps: no working clang on PATH (set TARTAN_CLANG)'
    return 2
  end
  ENV['TARTAN_CLANG'] = clang
  tree = options[:tree] ? File.expand_path(options[:tree]) : locate_tree(options[:fetch])
  unless tree
    warn "cruby_clamps: no CRuby #{TAG} tree in #{CACHE_DIR}; pass --fetch or --tree"
    return 2
  end
  config_include = ensure_config(tree)
  unless config_include
    warn "cruby_clamps: cannot configure the CRuby tree at #{tree}"
    return 2
  end
  files = Dir.glob(File.join(tree, '*.c'))
  if files.empty?
    warn "cruby_clamps: no .c files under #{tree}"
    return 2
  end
  measured = measure(tree, files, config_include)
  if options[:json]
    puts JSON.pretty_generate(measured)
  else
    counts = measured['counts']
    puts "cruby_clamps: tag=#{measured['tag']} files=#{measured['files_total']} " \
         "parsed=#{measured['files_parsed']} obligations=#{measured['obligations'].size} " \
         "proven=#{counts['proven']} refuted=#{counts['refuted']} cutoff=#{counts['cutoff']}"
    measured['obligations'].each do |obligation|
      puts "  #{obligation['file']}:#{obligation['line']} #{obligation['function']} " \
           "#{obligation['shape']} #{obligation['verdict']}"
    end
    measured['parse_errors'].each do |entry|
      puts "  parse error #{entry['file']}: #{entry['message']}"
    end
  end
  return 1 if options[:write] && write_baseline(measured)
  return 0 if options[:write]

  options[:check] ? check_baseline(measured) : 0
end

def locate_tree(fetch)
  root = File.join(CACHE_DIR, "ruby-#{TAG.delete_prefix('v')}")
  return root if Dir.exist?(root) && !Dir.glob(File.join(root, '*.c')).empty?
  return nil unless fetch

  fetch_tree(root)
end

def fetch_tree(root)
  FileUtils.mkdir_p(CACHE_DIR)
  warn "cruby_clamps: fetching ruby #{TAG} into #{root}"
  Dir.mktmpdir('tartan-cruby-clamps') do |dir|
    tarball = File.join(dir, 'ruby.tar.gz')
    url = "https://codeload.github.com/ruby/ruby/tar.gz/refs/tags/#{TAG}"
    _, error, status = Open3.capture3('curl', '-fsSL', '-o', tarball, url)
    raise "cruby_clamps: cannot download #{url}: #{error.strip}" unless status.success?

    _, error, status = Open3.capture3('tar', '-xzf', tarball, '-C', dir)
    raise "cruby_clamps: cannot unpack #{tarball}: #{error.strip}" unless status.success?

    unpacked = Dir.children(dir).find { |entry| entry.start_with?('ruby-') }
    raise 'cruby_clamps: the archive has no ruby-* directory' unless unpacked

    FileUtils.mv(File.join(dir, unpacked), root)
  end
  root
rescue StandardError => error
  warn "cruby_clamps: #{error.message}"
  nil
end

def ensure_config(tree)
  existing = config_include_dir(tree)
  return existing if existing
  return nil unless configure_tree?(tree)

  config_include_dir(tree)
end

def config_include_dir(tree)
  config = Dir.glob(File.join(tree, '.ext', 'include', '*', 'ruby', 'config.h')).first
  return nil unless config

  File.dirname(config, 2)
end

def configure_tree?(tree)
  warn "cruby_clamps: configuring #{tree}"
  commands = []
  # The shipped configure script knows the archive's layout; regenerating it
  # with a newer autoconf can point config.h at headers the runner does not expose.
  commands << ['sh', 'autogen.sh'] unless File.file?(File.join(tree, 'configure'))
  commands << ['./configure', '--disable-install-doc']
  commands.each do |command|
    _output, error, status = Open3.capture3(*command, chdir: tree)
    next if status.success?

    warn "cruby_clamps: #{command.join(' ')} failed: #{first_line(error)}"
    return false
  end
  true
end

def measure(tree, files, config_include)
  includes = ['--include', File.join(tree, 'include'), '--include', tree, '--include', config_include]
  results = parallel_map(files) { |file| verify_file(file, includes, tree) }
  obligations = []
  parse_errors = []
  results.each do |entry|
    if entry['parse_error']
      parse_errors << entry['parse_error']
    else
      obligations.concat(entry['obligations'])
    end
  end
  obligations.sort_by! { |row| [row['file'], row['line'].to_i, row['function'], row['shape']] }
  counts = { 'proven' => 0, 'refuted' => 0, 'cutoff' => 0 }
  obligations.each { |row| counts[row['verdict']] = counts.fetch(row['verdict'], 0) + 1 }
  {
    'schema_version' => SCHEMA_VERSION,
    'tag' => TAG,
    'files_total' => files.size,
    'files_parsed' => files.size - parse_errors.size,
    'files_with_obligations' => obligations.map { |row| row['file'] }.uniq.size,
    'obligations' => obligations,
    'counts' => counts,
    'parse_errors' => parse_errors.sort_by { |row| row['file'] }
  }
end

def verify_file(file, includes, tree)
  output, error, status = Open3.capture3(TARTAN_BIN, 'c-verify', '--format', 'json', *includes, file)
  if status.exitstatus == 2
    message = first_line(error).gsub(tree, '<tree>')
    return { 'parse_error' => { 'file' => File.basename(file), 'message' => message } }
  end

  results = parse_results(output)
  if results.nil?
    message = "no JSON output: #{first_line(error)}".gsub(tree, '<tree>')
    return { 'parse_error' => { 'file' => File.basename(file), 'message' => message } }
  end

  obligations = results.map do |row|
    {
      'file' => File.basename(row['file'].to_s),
      'line' => row['line'].to_i,
      'function' => row['function'].to_s,
      'shape' => row['shape'].to_s,
      'verdict' => row['verdict'].to_s
    }
  end
  { 'obligations' => obligations }
end

def first_line(text)
  line = text.to_s.lines.first.to_s.strip
  line.empty? ? 'unknown error' : line
end

def parse_results(output)
  text = output.to_s
  start = text.index('{')
  return nil unless start

  parsed = JSON.parse(text[start..])
  return nil unless parsed.is_a?(Hash) && parsed['results'].is_a?(Array)

  parsed['results'].grep(Hash)
rescue JSON::ParserError
  nil
end

def parallel_map(items)
  queue = Queue.new
  items.each_with_index { |item, index| queue << [index, item] }
  results = Array.new(items.size)
  workers = [JOBS, items.size].min
  threads = Array.new(workers) do
    Thread.new do
      loop do
        index, item = begin
          queue.pop(true)
        rescue ThreadError
          break
        end
        results[index] = yield(item)
      end
    end
  end
  threads.each(&:join)
  results
end

def write_baseline(measured)
  File.write(BASELINE, "#{JSON.pretty_generate(measured)}\n")
  puts "cruby_clamps: wrote #{File.basename(BASELINE)}"
  false
rescue StandardError => error
  warn "cruby_clamps: cannot write #{BASELINE}: #{error.message}"
  true
end

def check_baseline(measured)
  unless File.file?(BASELINE)
    warn "cruby_clamps: missing #{BASELINE}; run --write-baseline"
    return 2
  end
  baseline = JSON.parse(File.read(BASELINE))
  problems = problems_for(baseline, measured)
  unless problems.empty?
    problems.each { |problem| warn "cruby_clamps: #{problem}" }
    return 1
  end
  puts 'cruby_clamps: baseline met'
  0
end

def problems_for(baseline, current)
  problems = []
  %w[files_total files_parsed files_with_obligations].each do |key|
    next if baseline[key].to_i == current[key].to_i

    problems << "#{key} changed from #{baseline[key]} to #{current[key]}"
  end
  counts = %w[proven refuted cutoff]
  counts.each do |key|
    before = baseline.dig('counts', key).to_i
    after = current.dig('counts', key).to_i
    problems << "#{key} changed from #{before} to #{after}" if before != after
  end
  before = obligation_keys(baseline_obligations(baseline))
  after = obligation_keys(current_obligations(current))
  (after - before).each { |key| problems << "new obligation #{key}" }
  (before - after).each { |key| problems << "missing obligation #{key}" }
  # Refuted and cutoff verdicts are expected only when the baseline records
  # them at the same location; a new or changed one fails above or here.
  baselined = baseline_obligations(baseline).to_h { |row| [obligation_key(row), row['verdict']] }
  current_obligations(current).each do |obligation|
    key = obligation_key(obligation)
    next if baselined[key] == obligation['verdict']

    problems << "refuted obligation #{describe(obligation)}" if obligation['verdict'] == 'refuted'
    problems << "unexpected cutoff #{describe(obligation)}" if obligation['verdict'] == 'cutoff'
  end
  before_errors = parse_error_lines(baseline)
  after_errors = parse_error_lines(current)
  (after_errors - before_errors).each { |line| problems << "new parse error #{line}" }
  (before_errors - after_errors).each { |line| problems << "parse error cleared #{line}" }
  problems
end

def parse_error_lines(document)
  errors = document['parse_errors'].is_a?(Array) ? document['parse_errors'] : []
  errors.map { |row| "#{row['file']}: #{row['message']}" }.sort
end

def baseline_obligations(baseline)
  baseline['obligations'].is_a?(Array) ? baseline['obligations'] : []
end

def current_obligations(current)
  current['obligations'].is_a?(Array) ? current['obligations'] : []
end

def obligation_keys(obligations)
  obligations.map do |row|
    "#{row['file']}:#{row['line']}:#{row['function']}:#{row['shape']}=#{row['verdict']}"
  end.sort
end

def obligation_key(obligation)
  "#{obligation['file']}:#{obligation['line']}:#{obligation['function']}:#{obligation['shape']}"
end

def describe(obligation)
  "#{obligation['file']}:#{obligation['line']} #{obligation['function']} (#{obligation['shape']})"
end

def choose_clang
  asked = ENV.fetch('TARTAN_CLANG', nil)
  return asked if asked && !asked.empty? && clang_works?(asked)

  candidates = ['clang'] + 22.downto(14).map { |v| "clang-#{v}" }
  candidates.find { |name| clang_works?(name) }
end

# A clang whose resource headers are missing cannot preprocess <stddef.h>, so
# every file degrades into error recovery and clamp obligations silently drop.
def clang_works?(name)
  path = find_executable(name)
  return false unless path

  _out, _err, status = Open3.capture3(path, '-E', '-x', 'c', '-', stdin_data: "#include <stddef.h>\n")
  status.success?
end

def find_executable(name)
  ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).each do |dir|
    candidate = File.join(dir, name)
    return candidate if File.executable?(candidate) && !File.directory?(candidate)
  end
  nil
end

exit main(ARGV)
