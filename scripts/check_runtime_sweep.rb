#!/usr/bin/env ruby
# frozen_string_literal: true

# Reproduces the runtime observation sweep in RUNTIME-SWEEP.md against pinned
# gems and pinned gem signatures.
#
# Runs `tartan runtime` over the committed drivers in
# spec/fixtures/runtime_sweep/ using the gem sources pinned in
# scripts/ruby_gem_corpus.txt and the RBS pinned at GEM_RBS_COMMIT, and
# compares the observed/violated/matched counts, violation rows (kind, symbol,
# parameter, expected type, observed class, reason), violation kind counts and
# matched symbols with scripts/runtime_sweep.json. --check fails on any drift; --write-baseline
# refreshes the baseline; --fetch downloads the pinned gem archives and
# gem_rbs_collection tree; --self-test exercises the comparison without
# tartan, Ruby gems or network. Exit codes: 0 baseline met, 1 drift or
# violation, 2 setup error.

require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'rubygems/package'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
TARTAN_BIN = ENV.fetch('TARTAN_BIN', File.join(ROOT, 'bin', 'tartan'))
CORPUS_FILE = File.join(__dir__, 'ruby_gem_corpus.txt')
BASELINE = File.expand_path('runtime_sweep.json', __dir__)
CACHE = ENV.fetch('TARTAN_RUBY_CORPUS_CACHE', File.join(Dir.home, '.cache', 'tartan', 'ruby-corpus'))
GEMRBS_CACHE = ENV.fetch('TARTAN_GEMRBS_CACHE', File.join(Dir.home, '.cache', 'tartan', 'gemrbs'))
GEM_RBS_COLLECTION = ENV.fetch('TARTAN_GEM_RBS_COLLECTION',
                               File.join(Dir.home, '.cache', 'tartan', 'gem_rbs_collection'))
GEM_RBS_COMMIT = '4c79a6c51162eb00619eaed6fa65241c0f1c421e'
DRIVER_DIR = File.join(ROOT, 'spec', 'fixtures', 'runtime_sweep')
SCHEMA_VERSION = 1

# Runtime dependency gems the drivers require but the 16-gem corpus does not
# include. They are fetched into the same cache and added to the driver load
# path so a clean Ruby install behaves like a developer machine.
EXTRA_GEMS = [
  { name: 'public_suffix', version: '7.0.5',
    sha256: '1a8bb08f1bbea19228d3bed6e5ed908d1cb4f7c2726d18bd9cadf60bc676f623' },
  { name: 'base64', version: '0.3.0',
    sha256: '27337aeabad6ffae05c265c450490628ef3ebd4b67be58257393227588f5a97b' }
].freeze

# Which extra load paths each driver needs, by gem name.
RUNTIME_DEPENDENCIES = {
  'addressable' => ['public_suffix'],
  'i18n' => ['concurrent-ruby'],
  'jwt' => ['base64'],
  'tzinfo' => ['concurrent-ruby']
}.freeze

# The 16 gems swept in RUNTIME-SWEEP.md. The RBS version directory comes from
# gem_rbs_collection and can differ from the installed gem version.
GEMS = [
  { name: 'addressable', version: '2.10.0', rbs: '2.10' },
  { name: 'ast', version: '2.4.3', rbs: '2.4' },
  { name: 'builder', version: '3.3.0', rbs: '3.3' },
  { name: 'concurrent-ruby', version: '1.3.8', rbs: '1.1' },
  { name: 'csv', version: '3.3.5', rbs: '3.3' },
  { name: 'diff-lcs', version: '1.6.2', rbs: '2.0' },
  { name: 'erubi', version: '1.13.1', rbs: '1.13' },
  { name: 'excon', version: '1.13.0', rbs: '1.12' },
  { name: 'i18n', version: '1.15.2', rbs: '1.10' },
  { name: 'jwt', version: '3.5.0', rbs: '3.3' },
  { name: 'rack', version: '2.2.26', rbs: '2.2' },
  { name: 'rake', version: '13.4.2', rbs: '13.4' },
  { name: 'regexp_parser', version: '2.13.4', rbs: '2.13' },
  { name: 'thor', version: '1.5.0', rbs: '1.5' },
  { name: 'tzinfo', version: '2.0.6', rbs: '2.0' },
  { name: 'zeitwerk', version: '2.8.3', rbs: '2.8' }
].freeze

def main(argv)
  options = { check: false, write: false, fetch: false, self_test: false, json: false }
  argv.each do |argument|
    case argument
    when '--check' then options[:check] = true
    when '--write-baseline' then options[:write] = true
    when '--fetch' then options[:fetch] = true
    when '--self-test' then options[:self_test] = true
    when '--json' then options[:json] = true
    when '-h', '--help'
      puts 'usage: ruby scripts/check_runtime_sweep.rb [--check | --write-baseline] [--fetch] [--json] [--self-test]'
      return 0
    else
      warn "runtime_sweep: unknown option #{argument}"
      return 2
    end
  end
  return self_test if options[:self_test]

  run(options)
end

def self_test
  base = {
    'schema_version' => SCHEMA_VERSION,
    'gems' => {
      'addressable' => {
        'observed' => 97, 'violated' => 0, 'matches' => 27, 'unobserved' => 119,
        'violations' => [], 'violation_kinds' => {}
      }
    }
  }
  raise 'clean sweep rejected' unless problems_for(base, base.dup).empty?

  violated = deep_copy(base)
  violated['gems']['addressable']['violated'] = 1
  violated['gems']['addressable']['violations'] = ['parameter|I18n#lookup|scope|Array|NilClass|NilClass is not Array']
  violated['gems']['addressable']['violation_kinds'] = { 'parameter' => 1 }
  problems = problems_for(base, violated)
  raise "new violation not caught: #{problems.inspect}" unless problems.any? { |line| line.include?('violated') }

  swapped = deep_copy(base)
  swapped['gems']['addressable']['matched_symbols'] = ['Addressable#other']
  problems = problems_for(base.merge('gems' => { 'addressable' => base['gems']['addressable'].merge(
    'matched_symbols' => ['Addressable#first']
  ) }), swapped)
  raise "matched-symbol drift not caught: #{problems.inspect}" unless problems.any? { |line| line.include?('matched') }

  drift = deep_copy(base)
  drift['gems']['addressable']['observed'] = 96
  problems = problems_for(base, drift)
  raise "observed drift not caught: #{problems.inspect}" unless problems.any? { |line| line.include?('observed') }

  extra = deep_copy(base)
  extra['gems']['addressable']['violations'] = ['parameter|I18n#lookup|scope|Array|NilClass|NilClass is not Array']
  problems = problems_for(base, extra)
  raise "violation set change not caught: #{problems.inspect}" unless problems.any? do |line|
    line.include?('violation')
  end

  reason_base = deep_copy(base)
  reason_base['gems']['addressable']['violated'] = 1
  reason_base['gems']['addressable']['violations'] =
    ['parameter|I18n#lookup|scope|Array|NilClass|NilClass is not Array']
  reason_base['gems']['addressable']['violation_kinds'] = { 'parameter' => 1 }
  reason_changed = deep_copy(reason_base)
  reason_changed['gems']['addressable']['violations'] =
    ['parameter|I18n#lookup|scope|Array|NilClass|String is not Array']
  problems = problems_for(reason_base, reason_changed)
  unless problems.any? { |line| line.include?('new violation') && line.include?('String is not Array') }
    raise "violation reason drift not caught: #{problems.inspect}"
  end

  category_changed = deep_copy(reason_base)
  category_changed['gems']['addressable']['violation_kinds'] = { 'return' => 1 }
  problems = problems_for(reason_base, category_changed)
  unless problems.any? { |line| line.include?('parameter violations changed from 1 to 0') }
    raise "violation category drift not caught: #{problems.inspect}"
  end

  document = {
    'methods' => [{
      'symbol' => 'Demo#run', 'status' => 'violated',
      'violations' => [{
        'kind' => 'return', 'symbol' => 'Demo#run', 'param' => nil,
        'expected' => 'String', 'actual' => 'Integer', 'reason' => 'Integer is not String'
      }]
    }]
  }
  rows = violation_rows(document)
  unless rows == ['return|Demo#run||String|Integer|Integer is not String']
    raise "violation rows lost reason: #{rows.inspect}"
  end

  kinds = violation_kinds(rows)
  raise "violation kinds lost category: #{kinds.inspect}" unless kinds == { 'return' => 1 }

  parsed = parse_summary('{"schema_version":1,"summary":{"observed":5,"violated":1,"matches":2,"unobserved":7},' \
                         '"methods":[]}')
  summary = parsed && parsed['summary']
  unless summary && summary['observed'] == 5 && summary['violated'] == 1
    raise "summary parser lost counts: #{parsed.inspect}"
  end

  raise 'invalid JSON should not parse' unless parse_summary('not json').nil?

  puts 'runtime_sweep self-test: comparison, drift and parser cases passed'
  0
end

def deep_copy(value)
  JSON.parse(JSON.generate(value))
end

def run(options)
  unless File.executable?(TARTAN_BIN)
    warn "runtime_sweep: tartan binary not found at #{TARTAN_BIN}"
    return 2
  end
  corpus = load_corpus(CORPUS_FILE)
  begin
    ensure_gem_rbs(options[:fetch])
    Dir.mktmpdir('tartan-runtime-sweep') do |dir|
      measured = measure(corpus, dir, options[:fetch])
      report(measured, options)
      return 1 if options[:write] && write_baseline(measured)
      return 0 if options[:write]

      options[:check] ? check_baseline(measured) : 0
    end
  rescue StandardError => error
    warn "runtime_sweep: #{error.message}"
    2
  end
end

def load_corpus(path)
  entries = {}
  File.readlines(path, chomp: true).each do |line|
    stripped = line.strip
    next if stripped.empty? || stripped.start_with?('#')

    name, version, sha256 = stripped.split
    entries[name] = { version: version, sha256: sha256 }
  end
  entries
end

def measure(corpus, dir, fetch)
  libs = {}
  GEMS.each do |spec|
    pinned = corpus[spec[:name]]
    raise "runtime_sweep: #{spec[:name]} is not in ruby_gem_corpus.txt" unless pinned
    raise "runtime_sweep: version mismatch for #{spec[:name]}" unless pinned[:version] == spec[:version]

    libs[spec[:name]] = lib_root(spec, ensure_gem(spec, pinned, fetch))
  end
  EXTRA_GEMS.each do |dep|
    pinned = { version: dep[:version], sha256: dep[:sha256] }
    libs[dep[:name]] = lib_root({ name: dep[:name], version: dep[:version] }, ensure_gem(dep, pinned, fetch))
  end
  gems = {}
  GEMS.each do |spec|
    rbs = ensure_rbs(spec, fetch)
    decl = File.join(dir, "#{spec[:name]}.json")
    convert(spec, rbs, decl)
    deps = RUNTIME_DEPENDENCIES.fetch(spec[:name], []).map { |name| libs[name] }
    gems[spec[:name]] = observe(spec, libs[spec[:name]], decl, deps)
  end
  { 'schema_version' => SCHEMA_VERSION, 'gem_rbs_commit' => GEM_RBS_COMMIT, 'gems' => gems }
end

def ensure_gem(spec, pinned, fetch)
  name = spec[:name]
  version = spec[:version]
  dir = File.join(CACHE, "#{name}-#{version}")
  lib = File.join(dir, 'lib')
  archive = File.join(CACHE, "#{name}-#{version}.gem")
  if File.directory?(lib)
    if File.file?(archive)
      actual = Digest::SHA256.file(archive).hexdigest
      unless actual == pinned[:sha256]
        raise "runtime_sweep: #{name}-#{version}.gem has sha256 #{actual}, expected #{pinned[:sha256]}"
      end
    end
    return lib
  end
  raise "runtime_sweep: no unpacked #{name}-#{version} at #{dir}; pass --fetch" unless fetch

  FileUtils.mkdir_p(CACHE)
  unless File.file?(archive)
    url = "https://rubygems.org/gems/#{name}-#{version}.gem"
    _, error, status = Open3.capture3('curl', '-fsSL', '-o', archive, url)
    raise "runtime_sweep: cannot download #{url}: #{error.strip}" unless status.success?
  end
  actual = Digest::SHA256.file(archive).hexdigest
  unless actual == pinned[:sha256]
    raise "runtime_sweep: #{name}-#{version}.gem has sha256 #{actual}, expected #{pinned[:sha256]}"
  end

  Gem::Package.new(archive).extract_files(dir)
  lib
end

def ensure_gem_rbs(fetch)
  root = File.join(GEM_RBS_COLLECTION, GEM_RBS_COMMIT)
  return root if Dir.exist?(File.join(root, 'gems'))
  raise "runtime_sweep: no gem_rbs_collection at #{root}; pass --fetch" unless fetch

  FileUtils.mkdir_p(GEM_RBS_COLLECTION)
  Dir.mktmpdir('tartan-gem-rbs') do |dir|
    tarball = File.join(dir, 'gem_rbs_collection.tar.gz')
    url = "https://codeload.github.com/ruby/gem_rbs_collection/tar.gz/#{GEM_RBS_COMMIT}"
    _, error, status = Open3.capture3('curl', '-fsSL', '-o', tarball, url)
    raise "runtime_sweep: cannot download #{url}: #{error.strip}" unless status.success?

    unpacked = File.join(dir, 'unpacked')
    FileUtils.mkdir_p(unpacked)
    _, error, status = Open3.capture3('tar', '-xzf', tarball, '-C', unpacked, '--strip-components=1')
    raise "runtime_sweep: cannot unpack #{tarball}: #{error.strip}" unless status.success?

    FileUtils.mv(unpacked, root)
  end
  root
end

# concurrent-ruby ships its entry point under lib/concurrent-ruby.
def lib_root(spec, lib)
  spec[:name] == 'concurrent-ruby' ? File.join(lib, 'concurrent-ruby') : lib
end

def ensure_rbs(spec, fetch)
  dir = File.join(GEMRBS_CACHE, spec[:name])
  return dir if Dir.glob(File.join(dir, '*.rbs')).any?

  raise "runtime_sweep: no RBS for #{spec[:name]} at #{dir}; pass --fetch" unless fetch

  source = File.join(GEM_RBS_COLLECTION, GEM_RBS_COMMIT, 'gems', spec[:name], spec[:rbs])
  raise "runtime_sweep: no RBS directory #{source}" unless Dir.exist?(source)

  FileUtils.mkdir_p(dir)
  Dir.glob(File.join(source, '*.rbs')).each { |path| FileUtils.cp(path, dir) }
  dir
end

def convert(spec, rbs_dir, decl)
  args = [TARTAN_BIN, 'declarations', '--gem', spec[:name], '--gem-version', spec[:version],
          '-o', decl, rbs_dir]
  _, error, status = Open3.capture3(*args)
  return if File.file?(decl)

  raise "runtime_sweep: declarations for #{spec[:name]} failed (#{status.exitstatus}): #{error.lines.first}"
end

def observe(spec, lib, decl, deps = [])
  driver = File.join(DRIVER_DIR, "#{spec[:name]}.rb")
  raise "runtime_sweep: missing driver #{driver}" unless File.file?(driver)

  args = [TARTAN_BIN, 'runtime', '--paths', lib, '--declarations', decl, '--format', 'json',
          '--', 'ruby', '-I', lib]
  deps.each { |path| args.push('-I', path) }
  args << driver
  output, error, status = Open3.capture3(*args)
  document = parse_summary(output)
  summary = document && document['summary']
  if summary.nil?
    raise "runtime_sweep: runtime for #{spec[:name]} produced no JSON (exit #{status.exitstatus}): #{error.lines.first}"
  end
  if status.exitstatus != 0 && status.exitstatus != 1
    raise "runtime_sweep: runtime for #{spec[:name]} exited #{status.exitstatus}: #{error.lines.first}"
  end

  violations = violation_rows(document)
  {
    'observed' => summary['observed'].to_i,
    'violated' => summary['violated'].to_i,
    'matches' => summary['matches'].to_i,
    'unobserved' => summary['unobserved'].to_i,
    'violations' => violations,
    'violation_kinds' => violation_kinds(violations),
    'matched_symbols' => matched_symbols(document)
  }
end

def parse_summary(output)
  text = output.to_s
  start = text.index('{')
  return nil unless start

  parsed = JSON.parse(text[start..])
  return nil unless parsed.is_a?(Hash) && parsed['summary'].is_a?(Hash)

  parsed
rescue JSON::ParserError
  nil
end

def violation_rows(document)
  methods = document['methods'].is_a?(Array) ? document['methods'] : []
  rows = []
  methods.each do |method|
    violations = method['violations']
    next unless violations.is_a?(Array)

    violations.each do |violation|
      rows << [
        violation['kind'], violation['symbol'], violation['param'],
        violation['expected'], violation['actual'], violation['reason']
      ].join('|')
    end
  end
  rows.uniq.sort
end

def violation_kinds(rows)
  counts = Hash.new(0)
  rows.each { |row| counts[row.split('|', 2).first] += 1 }
  counts.sort.to_h
end

# Which methods matched, not just how many: a swap that keeps the counts
# identical is still drift.
def matched_symbols(document)
  methods = document['methods'].is_a?(Array) ? document['methods'] : []
  methods.select { |method| method['status'] == 'matches' }.map { |method| method['symbol'].to_s }.sort
end

def report(measured, options)
  if options[:json]
    puts JSON.pretty_generate(measured)
    return
  end
  totals = Hash.new(0)
  measured['gems'].each_value do |row|
    totals['observed'] += row['observed']
    totals['violated'] += row['violated']
    totals['matches'] += row['matches']
    totals['unobserved'] += row['unobserved']
  end
  puts "runtime_sweep: gems=#{measured['gems'].size} observed=#{totals['observed']} " \
       "violated=#{totals['violated']} matches=#{totals['matches']} unobserved=#{totals['unobserved']}"
  measured['gems'].each do |name, row|
    puts "  #{name}: observed=#{row['observed']} violated=#{row['violated']} " \
         "matches=#{row['matches']} unobserved=#{row['unobserved']}"
  end
end

def write_baseline(measured)
  File.write(BASELINE, "#{JSON.pretty_generate(measured)}\n")
  puts "runtime_sweep: wrote #{File.basename(BASELINE)}"
  false
rescue StandardError => error
  warn "runtime_sweep: cannot write #{BASELINE}: #{error.message}"
  true
end

def check_baseline(measured)
  unless File.file?(BASELINE)
    warn "runtime_sweep: missing #{BASELINE}; run --write-baseline"
    return 2
  end
  baseline = JSON.parse(File.read(BASELINE))
  problems = problems_for(baseline, measured)
  unless problems.empty?
    problems.each { |problem| warn "runtime_sweep: #{problem}" }
    return 1
  end
  puts 'runtime_sweep: baseline met'
  0
end

def problems_for(baseline, current)
  problems = []
  base_gems = baseline['gems'].is_a?(Hash) ? baseline['gems'] : {}
  current_gems = current['gems'].is_a?(Hash) ? current['gems'] : {}
  (current_gems.keys | base_gems.keys).sort.each do |name|
    before = base_gems[name]
    after = current_gems[name]
    unless before && after
      problems << "#{name}: #{before ? 'missing from current run' : 'not in baseline'}"
      next
    end
    %w[observed violated matches unobserved].each do |key|
      problems << "#{name}: #{key} changed from #{before[key]} to #{after[key]}" if before[key].to_i != after[key].to_i
    end
    before_rows = before['violations'].is_a?(Array) ? before['violations'] : []
    after_rows = after['violations'].is_a?(Array) ? after['violations'] : []
    (after_rows - before_rows).each { |row| problems << "#{name}: new violation #{row}" }
    (before_rows - after_rows).each { |row| problems << "#{name}: missing violation #{row}" }
    before_kinds = before['violation_kinds'].is_a?(Hash) ? before['violation_kinds'] : {}
    after_kinds = after['violation_kinds'].is_a?(Hash) ? after['violation_kinds'] : {}
    (before_kinds.keys | after_kinds.keys).sort.each do |kind|
      next if before_kinds[kind].to_i == after_kinds[kind].to_i

      problems << "#{name}: #{kind} violations changed from #{before_kinds[kind].to_i} to #{after_kinds[kind].to_i}"
    end
    before_matches = before['matched_symbols'].is_a?(Array) ? before['matched_symbols'] : []
    after_matches = after['matched_symbols'].is_a?(Array) ? after['matched_symbols'] : []
    (after_matches - before_matches).each { |row| problems << "#{name}: newly matched #{row}" }
    (before_matches - after_matches).each { |row| problems << "#{name}: no longer matched #{row}" }
  end
  problems
end

exit main(ARGV)
