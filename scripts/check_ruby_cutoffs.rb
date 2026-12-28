#!/usr/bin/env ruby
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'net/http'
require 'open3'
require 'rubygems/package'
require 'tmpdir'
require 'uri'

# Measures the first cutoff of every Ruby method in a pinned gem corpus. The
# ranking is frontend-only (no Lean run), so the baseline in ruby_cutoffs.json
# can be refreshed and checked without proving the corpus.

ROOT = File.expand_path('..', __dir__)
CORPUS_FILE = File.join(__dir__, 'ruby_gem_corpus.txt')
BASELINE = File.join(__dir__, 'ruby_cutoffs.json')
HELPER = File.join(__dir__, 'measure_ruby_cutoffs.cr')
CACHE = ENV['TARTAN_RUBY_CORPUS_CACHE'] || File.join(Dir.home || Dir.tmpdir, '.cache', 'tartan', 'ruby-corpus')
CALL_PREFIX = 'cannot determine the return type of '
ABSTRACT_PREFIX = 'abstract method without body: '
INTERNAL_PREFIX = 'internal error: '

def load_corpus(path)
  entries = []
  File.readlines(path, chomp: true).each_with_index do |line, index|
    stripped = line.strip
    next if stripped.empty? || stripped.start_with?('#')

    fields = stripped.split
    raise "#{path}:#{index + 1}: expected name, version and sha256" unless fields.size == 3

    entries << { name: fields[0], version: fields[1], sha256: fields[2] }
  end
  raise "#{path}: corpus is empty" if entries.empty?

  entries
end

def ensure_gem(gem, fetch)
  dir = unpacked_dir(gem)
  archive = archive_path(gem)
  if File.directory?(File.join(dir, 'lib'))
    if File.file?(archive)
      actual = sha256_of(archive)
      unless actual == gem[:sha256]
        die "ruby_cutoffs: #{gem[:name]}-#{gem[:version]}.gem has sha256 #{actual}, expected #{gem[:sha256]}"
      end
    end
    return File.join(dir, 'lib')
  end

  unless fetch
    die "ruby_cutoffs: no unpacked #{gem[:name]}-#{gem[:version]} at #{dir}; pass --fetch to download pinned gems"
  end

  FileUtils.mkdir_p(CACHE)
  download("https://rubygems.org/gems/#{gem[:name]}-#{gem[:version]}.gem", archive) unless File.file?(archive)
  actual = sha256_of(archive)
  unless actual == gem[:sha256]
    die "ruby_cutoffs: #{gem[:name]}-#{gem[:version]}.gem has sha256 #{actual}, expected #{gem[:sha256]}"
  end
  Gem::Package.new(archive).extract_files(dir)
  File.join(dir, 'lib')
end

def unpacked_dir(gem)
  File.join(CACHE, "#{gem[:name]}-#{gem[:version]}")
end

def archive_path(gem)
  File.join(CACHE, "#{gem[:name]}-#{gem[:version]}.gem")
end

def sha256_of(path)
  Digest::SHA256.file(path).hexdigest
end

def run_helper(libs)
  cmd = [File.join(ROOT, 'scripts', 'with_prism.sh'), 'crystal', 'run', HELPER, '--', *libs]
  stdout, stderr, status = Open3.capture3(*cmd, chdir: ROOT)
  die "ruby_cutoffs: measurement failed: #{stderr.strip}" unless status.success?

  JSON.parse(stdout)
end

def report_text(document)
  corpus = document['corpus']
  lines = [
    "ruby-cutoffs: #{corpus['gems']} gems, #{corpus['files']} files, #{corpus['methods']} methods, " \
    "#{corpus['cutoffs']} cutoffs (#{corpus['file_cutoffs']} file-level), #{corpus['parse_errors']} parse errors"
  ]
  document['reasons'].sort_by { |reason, _count| reason }.each do |reason, count|
    lines << format('  %-32s %d', reason, count)
  end
  lines << 'constructs:'
  document['constructs'].first(20).each do |entry|
    lines << format('  %6d  %s', entry['count'], entry['label'])
  end
  lines << 'callees:'
  document['callees'].each do |entry|
    lines << format('  %6d  %s', entry['count'], entry['name'])
  end
  unless document['file_constructs'].empty?
    lines << 'file-level constructs:'
    document['file_constructs'].first(10).each do |entry|
      lines << format('  %6d  %s', entry['count'], entry['label'])
    end
  end
  lines.join("\n")
end

def self_test
  raw = {
    'files' => 3, 'translated_files' => 2, 'parse_errors' => 1, 'methods' => 4, 'cutoffs' => 6,
    'file_cutoffs' => 1,
    'reasons' => { 'cutoff.dynamic_dispatch' => 2, 'cutoff.unsupported_syntax' => 4 },
    'messages' => [
      { 'reason' => 'cutoff.dynamic_dispatch', 'message' => "#{CALL_PREFIX}[]", 'count' => 2 },
      { 'reason' => 'cutoff.unsupported_syntax', 'message' => 'a splat argument is not modelled', 'count' => 3 },
      { 'reason' => 'cutoff.unsupported_syntax', 'message' => "#{ABSTRACT_PREFIX}call", 'count' => 1 }
    ],
    'file_messages' => [
      { 'reason' => 'cutoff.unsupported_syntax', 'message' => '`super` is not modelled', 'count' => 1 }
    ],
    'errors' => [{ 'file' => 'broken.rb', 'message' => 'parse error' }]
  }
  document = build_document(raw, 1)
  problems = []
  calls = document['constructs'].find { |entry| entry['label'] == 'a call whose return type nothing declares' }
  problems << 'call grouping' unless calls && calls['count'] == 2
  abstract = document['constructs'].find { |entry| entry['label'] == 'an abstract method without a body' }
  problems << 'abstract grouping' unless abstract && abstract['count'] == 1
  problems << 'callee extraction' unless document['callees'] == [{ 'name' => '[]', 'count' => 2 }]
  file_entry = document['file_constructs'].first
  problems << 'file construct' unless file_entry && file_entry['count'] == 1
  Dir.mktmpdir('ruby-cutoffs-self-test') do |dir|
    path = File.join(dir, 'baseline.json')
    save_baseline(path, document)
    problems << 'baseline round trip' unless read_baseline(path) == document
    changed = JSON.parse(JSON.generate(document))
    changed['corpus']['methods'] = 5
    problems << 'comparison catches drift' if compare_documents(document, changed).empty?
  end
  unless problems.empty?
    warn "ruby_cutoffs self-test failed: #{problems.join(', ')}"
    exit 1
  end
  puts 'ruby_cutoffs self-test: grouping, baseline round trip and drift caught'
end

def build_document(raw, gems)
  constructs, callees = normalize_constructs(raw['messages'])
  file_constructs, = normalize_constructs(raw['file_messages'])
  cache_root = "#{File.expand_path(CACHE)}/"
  {
    'schema_version' => 1,
    'corpus' => {
      'gems' => gems,
      'files' => raw['files'],
      'translated_files' => raw['translated_files'],
      'parse_errors' => raw['parse_errors'],
      'methods' => raw['methods'],
      'cutoffs' => raw['cutoffs'],
      'file_cutoffs' => raw['file_cutoffs']
    },
    'reasons' => raw['reasons'],
    'constructs' => constructs,
    'file_constructs' => file_constructs,
    'callees' => callees.sort_by { |name, count| [-count, name] }.first(20).map do |name, count|
      { 'name' => name, 'count' => count }
    end,
    'parse_error_files' => raw['errors'].map { |entry| entry['file'].delete_prefix(cache_root) }.sort
  }
end

def normalize_constructs(messages)
  _calls, callees = normalize_calls(messages)
  grouped = Hash.new(0)
  reasons = {}
  messages.each do |entry|
    label, reason = construct_label(entry['message'], entry['reason'])
    grouped[label] += entry['count']
    reasons[label] ||= reason
  end
  constructs = grouped.map do |label, count|
    { 'label' => label, 'reason' => reasons[label], 'count' => count }
  end
  [constructs.sort_by { |entry| [-entry['count'], entry['label']] }, callees]
end

def normalize_calls(messages)
  calls = messages.select { |entry| entry['message'].start_with?(CALL_PREFIX) }
  callees = Hash.new(0)
  calls.each do |entry|
    callees[entry['message'].delete_prefix(CALL_PREFIX)] += entry['count']
  end
  [calls.sum { |entry| entry['count'] }, callees]
end

def construct_label(message, reason)
  if message.start_with?(CALL_PREFIX)
    return ['a call whose return type nothing declares',
            'cutoff.dynamic_dispatch,cutoff.missing_contract']
  end
  return ['an abstract method without a body', 'cutoff.unsupported_syntax'] if message.start_with?(ABSTRACT_PREFIX)
  return ['an internal frontend error', 'cutoff.unsupported_syntax'] if message.start_with?(INTERNAL_PREFIX)

  [message, reason]
end

def save_baseline(path, document)
  File.write(path, "#{JSON.pretty_generate(document)}\n")
end

def read_baseline(path)
  document = JSON.parse(File.read(path))
  raise "#{path}: expected schema_version 1" unless document['schema_version'] == 1

  document
end

def compare_documents(baseline, current)
  problems = []
  baseline_corpus = baseline['corpus'] || {}
  current_corpus = current['corpus'] || {}
  baseline_corpus.each do |key, value|
    problems << "corpus #{key} changed from #{value} to #{current_corpus[key]}" unless current_corpus[key] == value
  end
  problems << 'cutoff reasons changed' if baseline['reasons'] != current['reasons']
  problems << 'cutoff constructs changed' if baseline['constructs'] != current['constructs']
  problems << 'file-level constructs changed' if baseline['file_constructs'] != current['file_constructs']
  problems << 'top callees changed' if baseline['callees'] != current['callees']
  problems << 'parse error files changed' if baseline['parse_error_files'] != current['parse_error_files']
  problems
end

def parse_options(args)
  options = { fetch: false, check: false, save: false, json: false, self_test: false, corpus: CORPUS_FILE }
  index = 0
  while index < args.size
    arg = args[index]
    case arg
    when '--fetch' then options[:fetch] = true
    when '--check' then options[:check] = true
    when '--save', '--write-baseline' then options[:save] = true
    when '--json' then options[:json] = true
    when '--self-test' then options[:self_test] = true
    when '-h', '--help' then options[:help] = true
    when '--corpus'
      index += 1
      die 'ruby_cutoffs: --corpus requires a path' if index >= args.size
      options[:corpus] = args[index]
    else
      die "ruby_cutoffs: unknown option #{arg}"
    end
    index += 1
  end
  options
end

def die(message)
  warn message
  exit 2
end

def download(url, destination, redirects = 3)
  raise "too many redirects fetching #{url}" if redirects.negative?

  response = Net::HTTP.get_response(URI(url))
  case response
  when Net::HTTPSuccess
    File.binwrite(destination, response.body)
  when Net::HTTPRedirection
    download(response['location'], destination, redirects - 1)
  else
    raise "GET #{url} returned #{response.code}"
  end
end

USAGE = <<~TEXT
  Usage: ruby scripts/check_ruby_cutoffs.rb [options]

  Measures the first cutoff of every Ruby method in the pinned gem corpus and
  compares it with scripts/ruby_cutoffs.json.

  Options:
    --fetch              Download and unpack missing pinned gems into the cache
    --save               Write the baseline to scripts/ruby_cutoffs.json
    --check              Fail when the report differs from the baseline
    --json               Print the normalized report as JSON
    --corpus PATH        Read the pinned gem list from PATH
    --self-test          Check grouping, baseline round trip and drift detection
    -h, --help           Show this help
TEXT

if __FILE__ == $PROGRAM_NAME
  options = parse_options(ARGV)
  if options[:help]
    puts USAGE
    exit 0
  end
  self_test if options[:self_test]
  exit 0 if options[:self_test]

  begin
    gems = load_corpus(options[:corpus])
    libs = gems.map { |gem| ensure_gem(gem, options[:fetch]) }
    raw = run_helper(libs)
    document = build_document(raw, gems.size)
  rescue StandardError => error
    die "ruby_cutoffs: #{error.message}"
  end
  if options[:save]
    save_baseline(BASELINE, document)
    puts "ruby_cutoffs: wrote #{BASELINE.delete_prefix("#{ROOT}/")} for #{gems.size} gems"
    exit 0
  end
  if options[:check]
    problems = compare_documents(read_baseline(BASELINE), document)
    unless problems.empty?
      problems.each { |problem| warn "ruby_cutoffs: #{problem}" }
      exit 1
    end
    puts "ruby_cutoffs: #{document['corpus']['gems']} gems match the pinned baseline"
    exit 0
  end
  puts(options[:json] ? JSON.pretty_generate(document) : report_text(document))
end
