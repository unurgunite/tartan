#!/usr/bin/env ruby
# frozen_string_literal: true

# Ratchet on the number and composition of assumptions a report carries.
# Assumptions may not grow: a new parameter annotation, contract or hypothesis
# needs a deliberate baseline update.

require 'json'
require 'open3'
require 'tmpdir'

ROOT = File.expand_path(ENV['TARTAN_REPO_ROOT'] || File.expand_path('..', __dir__))
BIN = ENV['TARTAN_BIN'] || File.join(ROOT, 'bin', 'tartan')
BASELINE = File.join(ROOT, 'scripts', 'assumptions.txt')
FIXTURES = File.join(ROOT, 'spec', 'fixtures', 'assumptions')

def read_baseline(path)
  rows = {}
  return rows unless File.exist?(path)
  File.readlines(path).each do |line|
    next if line.start_with?('#') || line.strip.empty?
    key, value = line.strip.split(/\s+/, 2)
    rows[key] = value.to_i
  end
  rows
end

def measure
  files = Dir.glob(File.join(FIXTURES, '**', '*.{cr,rb}')).sort
  abort 'check_assumptions: no fixture files found' if files.empty?
  out, err, status = Open3.capture3(BIN, 'verify', *files, '--format', 'json')
  abort "check_assumptions: tartan verify failed (#{status.exitstatus}): #{err}" if status.exitstatus > 1
  counts = Hash.new(0)
  out.each_line do |line|
    next if line.strip.empty?
    report = JSON.parse(line)
    (report['assumptions'] || []).each { |item| counts[item['source']] += 1 }
  end
  counts['total'] = counts.values.sum
  counts
end

def write_baseline(path, counts)
  File.open(path, 'w') do |io|
    io.puts '# Assumption ratchet baseline for spec/fixtures/assumptions.'
    counts.sort.each { |key, value| io.puts "#{key}\t#{value}" }
  end
end

def compare(expected, actual)
  problems = []
  expected.each do |key, value|
    problems << "#{key} rose from #{value} to #{actual.fetch(key, 0)}" if actual.fetch(key, 0) > value
  end
  problems << 'total rose' if actual.fetch('total', 0) > expected.fetch('total', 0)
  problems
end

if ARGV.include?('--self-test')
  expected = { 'total' => 1, 'annotation' => 1 }
  problems = compare(expected, { 'total' => 2, 'annotation' => 2 })
  abort 'check_assumptions self-test missed growth' if problems.empty?
  puts 'check_assumptions self-test: growth caught'
  exit 0
end

abort "check_assumptions: tartan binary not found at #{BIN}; build with ./scripts/with_prism.sh shards build" unless File.executable?(BIN)
counts = measure
if ARGV.include?('--write-baseline')
  write_baseline(BASELINE, counts)
  puts "check_assumptions: wrote #{BASELINE} (#{counts['total']} assumptions)"
  exit 0
end

expected = read_baseline(BASELINE)
abort 'check_assumptions: baseline is missing; run with --write-baseline' if expected.empty?
problems = compare(expected, counts)
unless problems.empty?
  warn "check_assumptions: #{problems.join('; ')}"
  exit 1
end
puts "check_assumptions: #{counts['total']} assumptions match the baseline"
