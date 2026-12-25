#!/usr/bin/env ruby
# frozen_string_literal: true

# Measures pinned external targets with the existing corpus harnesses, keeps
# agreement and unsupported counters in a checked-in baseline, and ratchets
# them.  Scheduled and manually dispatched CI runs fetch the pinned trees into
# the local cache and compare the result with the baseline.
#
#   ruby scripts/check_external_targets.rb --fetch --check
#   ruby scripts/check_external_targets.rb --save
#   ruby scripts/check_external_targets.rb --self-test

require 'fileutils'
require 'json'
require 'open3'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
BASELINE = File.join(__dir__, 'external_targets.json')
SCHEMA_VERSION = 1
TARTAN_BIN = ENV['TARTAN_BIN'] || File.join(ROOT, 'bin', 'tartan')
DOCSCRIBE_CACHE = ENV['TARTAN_DOCSCRIBE_CACHE'] ||
                  File.join(Dir.home || Dir.tmpdir, '.cache', 'tartan', 'docscribe')
TARGETS = {
  'cruby' => {
    'script' => File.join(__dir__, 'check_cruby_corpus.rb'),
    'floor' => %w[agreement proven],
    'ceiling' => %w[disagreement unsupported],
    'stable' => %w[files]
  },
  'rbs' => {
    'script' => File.join(__dir__, 'check_rbs_corpus.rb'),
    'floor' => %w[converted],
    'ceiling' => %w[diagnosed failed],
    'stable' => %w[gems files]
  },
  'docscribe' => {
    'commit' => '1d6dcc1a68c1705ca36a412f472c8a5e4155f7b2',
    'url' => 'https://codeload.github.com/unurgunite/docscribe-tartan/tar.gz/1d6dcc1a68c1705ca36a412f472c8a5e4155f7b2',
    'floor' => %w[methods proven],
    'ceiling' => %w[cutoff refuted],
    'stable' => []
  }
}.freeze

def measure(fetch)
  TARGETS.each_key.to_h { |name| [name, name == 'docscribe' ? run_docscribe(fetch) : run_target(name, fetch)] }
end

def run_docscribe(fetch)
  root = docscribe_root(fetch)
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  stdout, stderr, status = Open3.capture3(TARTAN_BIN, 'coverage', File.join(root, 'lib'), '--format', 'json',
                                          chdir: ROOT)
  elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
  unless status.success? || !stdout.strip.empty?
    abort "external_targets: docscribe failed with #{status.exitstatus}: #{stderr.strip}"
  end
  document = JSON.parse(stdout)
  summary = document['summary'] || {}
  {
    'methods' => summary['total_methods'].to_i,
    'proven' => summary['proven'].to_i,
    'conditional' => summary['conditional'].to_i,
    'cutoff' => summary['cutoff'].to_i,
    'refuted' => summary['refuted'].to_i,
    'time_ms' => elapsed_ms
  }
rescue JSON::ParserError => error
  abort "external_targets: docscribe produced invalid JSON: #{error.message}"
end

def run_target(name, fetch)
  script = TARGETS.fetch(name).fetch('script')
  args = [script]
  args << '--fetch' if fetch
  args << '--json'
  stdout, stderr, status = Open3.capture3(RbConfig.ruby, *args, chdir: ROOT)
  unless status.success? || !stdout.strip.empty?
    abort "external_targets: #{name} failed with #{status.exitstatus}: #{stderr.strip}"
  end
  document = JSON.parse(stdout)
  values = case name
           when 'cruby'
             {
               'files' => count_value(document['files']),
               'methods' => count_value(document['methods']),
               'proven' => count_value(document['proven']),
               'agreement' => count_value(document['agreement']),
               'disagreement' => count_value(document['disagreement']),
               'unsupported' => count_value(document['unsupported'])
             }
           when 'rbs'
             document.slice('gems', 'files', 'converted', 'diagnosed', 'failed')
           else
             document
           end
  values.transform_values(&:to_i)
rescue JSON::ParserError => error
  abort "external_targets: #{name} produced invalid JSON: #{error.message}"
end

def docscribe_root(fetch)
  commit = TARGETS.fetch('docscribe').fetch('commit')
  root = File.join(DOCSCRIBE_CACHE, "docscribe-tartan-#{commit}")
  return root if File.directory?(root)

  unless fetch
    abort "external_targets: no unpacked docscribe-tartan at #{root}; pass --fetch to download the pinned commit"
  end

  FileUtils.mkdir_p(DOCSCRIBE_CACHE)
  Dir.mktmpdir('tartan-docscribe-fetch') do |dir|
    tarball = File.join(dir, 'docscribe.tar.gz')
    _, error, status = Open3.capture3('curl', '-fsSL', '-o', tarball, TARGETS.fetch('docscribe').fetch('url'))
    abort "external_targets: cannot fetch docscribe-tartan: #{error.strip}" unless status.success?
    _, error, status = Open3.capture3('tar', '-xzf', tarball, '-C', dir)
    abort "external_targets: cannot unpack docscribe-tartan: #{error.strip}" unless status.success?
    unpacked = Dir.children(dir).find { |entry| entry.start_with?('docscribe-tartan-') }
    abort 'external_targets: fetched docscribe archive has no root directory' unless unpacked
    FileUtils.mv(File.join(dir, unpacked), root)
  end
  root
end

def count_value(value)
  value.is_a?(Array) ? value.size : value.to_i
end

def report(document, problems)
  "#{JSON.pretty_generate('schema_version' => SCHEMA_VERSION, 'targets' => document, 'problems' => problems)}\n"
end

def self_test
  baseline = {
    'cruby' => { 'files' => 120, 'methods' => 300, 'proven' => 15, 'agreement' => 15, 'disagreement' => 0,
                 'unsupported' => 188 },
    'rbs' => { 'gems' => 5, 'files' => 9, 'converted' => 381, 'diagnosed' => 61, 'failed' => 0 },
    'docscribe' => { 'methods' => 175, 'proven' => 54, 'conditional' => 2, 'cutoff' => 119, 'refuted' => 0,
                     'time_ms' => 1200 }
  }
  checks = []
  checks << 'agreement floor' if compare(baseline, baseline).any?
  dropped = baseline.merge('cruby' => baseline['cruby'].merge('agreement' => 14))
  checks << 'agreement drop' unless compare(baseline, dropped).any? { |line| line.include?('agreement fell') }
  disagreement = baseline.merge('cruby' => baseline['cruby'].merge('disagreement' => 1))
  checks << 'disagreement rise' unless compare(baseline, disagreement).any? do |line|
    line.include?('disagreement rose')
  end
  unsupported = baseline.merge('cruby' => baseline['cruby'].merge('unsupported' => 189))
  checks << 'unsupported rise' unless compare(baseline, unsupported).any? { |line| line.include?('unsupported rose') }
  converted = baseline.merge('rbs' => baseline['rbs'].merge('converted' => 380))
  checks << 'converted drop' unless compare(baseline, converted).any? { |line| line.include?('converted fell') }
  proven = baseline.merge('docscribe' => baseline['docscribe'].merge('proven' => 53))
  checks << 'proven drop' unless compare(baseline, proven).any? { |line| line.include?('proven fell') }
  refuted = baseline.merge('docscribe' => baseline['docscribe'].merge('refuted' => 1))
  checks << 'refuted rise' unless compare(baseline, refuted).any? { |line| line.include?('refuted rose') }
  timing = baseline.merge('docscribe' => baseline['docscribe'].merge('time_ms' => 9999))
  checks << 'time ignored' unless compare(baseline, timing).empty?
  Dir.mktmpdir('external-targets-self-test') do |dir|
    path = File.join(dir, 'baseline.json')
    File.write(path, "#{JSON.pretty_generate('schema_version' => SCHEMA_VERSION, 'targets' => baseline)}\n")
    checks << 'baseline round trip' unless counters(read_baseline(path)) == counters('targets' => baseline)
  end
  unless checks.empty?
    warn "external_targets self-test failed: #{checks.join(', ')}"
    exit 1
  end
  puts 'external_targets self-test: agreement floors and disagreement/unsupported ceilings caught'
end

def compare(baseline, actual)
  problems = []
  baseline.each do |name, expected|
    found = actual[name]
    unless found
      problems << "#{name}: target is missing from the report"
      next
    end
    spec = TARGETS[name]
    spec['stable'].each do |key|
      next unless expected.key?(key) && found[key.to_s] != expected[key]

      problems << "#{name} #{key} changed from #{expected[key]} to #{found[key]}"
    end
    spec['floor'].each do |key|
      next unless expected.key?(key) && found[key].to_i < expected[key]

      problems << "#{name} #{key} fell from #{expected[key]} to #{found[key]}"
    end
    spec['ceiling'].each do |key|
      next unless expected.key?(key) && found[key].to_i > expected[key]

      problems << "#{name} #{key} rose from #{expected[key]} to #{found[key]}"
    end
  end
  problems
end

def counters(document)
  document.fetch('targets').transform_values do |values|
    values.except('time_ms').transform_values(&:to_i)
  end
end

def read_baseline(path)
  JSON.parse(File.read(path))
rescue JSON::ParserError => error
  abort "external_targets: cannot parse baseline #{path}: #{error.message}"
end

if ARGV.include?('--self-test')
  self_test
  exit 0
end

fetch = ARGV.include?('--fetch')
check = ARGV.include?('--check')
save = ARGV.include?('--save') || ARGV.include?('--write-baseline')
json = ARGV.include?('--json')
unknown = ARGV.reject { |arg| %w[--fetch --check --save --write-baseline --json -h --help].include?(arg) }
unless unknown.empty?
  warn "external_targets: unknown option #{unknown.first}"
  exit 2
end
if ARGV.include?('-h') || ARGV.include?('--help')
  puts 'Usage: check_external_targets.rb [--fetch] [--check | --save] [--json] [--self-test]'
  exit 0
end

actual = measure(fetch)
if save
  File.write(BASELINE, "#{JSON.pretty_generate('schema_version' => SCHEMA_VERSION, 'targets' => actual)}\n")
  puts "external_targets: wrote #{BASELINE}"
  exit 0
end

problems = []
if check
  unless File.file?(BASELINE)
    warn "external_targets: baseline missing at #{BASELINE}"
    exit 2
  end
  baseline = read_baseline(BASELINE)
  unless baseline['schema_version'] == SCHEMA_VERSION
    warn "external_targets: unsupported baseline schema #{baseline['schema_version']}"
    exit 2
  end
  problems = compare(counters(baseline), actual)
  problems.each { |line| warn "external_targets: #{line}" }
end

if json
  print report(actual, problems)
else
  actual.each do |name, values|
    puts "external_targets: #{name} #{values.map { |key, value| "#{key}=#{value}" }.join(' ')}"
  end
  puts 'external_targets: counters match the pinned baseline' if check && problems.empty?
end

exit(check && !problems.empty? ? 1 : 0)
