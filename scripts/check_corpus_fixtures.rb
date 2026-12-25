#!/usr/bin/env ruby
# frozen_string_literal: true

# Runs the recorded corpus fixtures against the built tartan binary and
# classifies each fixture as verified, cutoff or mismatch.
#
#   ruby scripts/check_corpus_fixtures.rb
#   ruby scripts/check_corpus_fixtures.rb --self-test

require 'json'
require 'open3'

TARTAN_BIN = ENV.fetch('TARTAN_BIN', File.expand_path('../bin/tartan', __dir__))
MANIFEST = File.expand_path('corpus_fixtures.txt', __dir__)

def main(argv)
  self_test = false
  manifest = MANIFEST
  index = 0
  while index < argv.size
    flag = argv[index]
    case flag
    when '--self-test' then self_test = true
    when '--manifest'
      index += 1
      manifest = argv[index].to_s
      if manifest.empty?
        warn 'corpus_fixtures: --manifest requires a path'
        return 2
      end
    when '-h', '--help'
      puts 'usage: check_corpus_fixtures.rb [--manifest PATH] [--self-test]'
      return 0
    else
      warn "corpus_fixtures: unknown option #{flag}"
      return 2
    end
    index += 1
  end

  unless File.executable?(TARTAN_BIN)
    warn "corpus_fixtures: tartan binary not found at #{TARTAN_BIN}"
    return 2
  end
  rows = read_rows(manifest)
  unless rows && !rows.empty?
    warn "corpus_fixtures: no fixture manifest at #{manifest}"
    return 2
  end

  counts, failures = run_rows(rows)
  if self_test
    bad = rows.first.dup
    bad[3] = 'proven:string'
    category = check_row(bad).first
    if category == 'mismatch'
      puts 'corpus_fixtures self-test: mismatched expectation caught'
    else
      warn 'corpus_fixtures self-test: the harness did not catch a mismatched expectation'
      return 1
    end
  end

  puts "corpus_fixtures: fixtures=#{rows.size} verified=#{counts['verified']} " \
       "cutoff=#{counts['cutoff']} mismatch=#{counts['mismatch']}"
  failures.each { |failure| warn "corpus_fixtures: #{failure}" }
  return 1 unless counts['mismatch'].zero?
  return 0 if self_test

  counts['verified'].zero? || counts['cutoff'].zero? ? 1 : 0
end

def read_rows(path)
  return nil unless File.exist?(path)

  File.readlines(path, chomp: true).each_with_object([]) do |line, rows|
    next if line.empty? || line.start_with?('#')

    cells = line.split("\t")
    rows << cells if cells.size >= 4
  end
end

def run_rows(rows)
  counts = { 'verified' => 0, 'cutoff' => 0, 'mismatch' => 0 }
  failures = []
  rows.each do |row|
    category, detail = check_row(row)
    counts[category] += 1
    failures << "#{row[1]} #{row[2]}: #{detail}" if category == 'mismatch'
  end
  [counts, failures]
end

def check_row(row)
  tool, path, symbol, expectation = row
  case tool
  when 'verify' then verify_result(path, symbol, expectation)
  when 'audit' then audit_result(path, symbol, expectation)
  else ['mismatch', "unknown tool #{tool}"]
  end
rescue error
  ['mismatch', "failed: #{error.message}"]
end

def verify_result(path, symbol, expectation)
  stdout, stderr, _status = tartan(['coverage', path, '--format', 'json'])
  report = json_after(stdout, '{"schema_version"')
  entry = report['methods'].find { |method| method['symbol'] == symbol }
  return ['mismatch', "method #{symbol} is not in coverage: #{stderr.strip}"] unless entry

  if expectation.start_with?('proven:')
    kind = expectation.split(':', 2).last
    return ['mismatch', "verdict is #{entry['verdict']}, expected proven"] unless entry['verdict'] == 'proven'

    method = ir_method(path, symbol)
    actual = method&.dig('return_type', 'kind')
    return ['mismatch', "return type is #{actual.inspect}, expected #{kind}"] unless actual == kind

    ['verified', "proven #{kind}"]
  elsif expectation.start_with?('cutoff.')
    return ['mismatch', "verdict is #{entry['verdict']}, expected #{expectation}"] unless entry['verdict'] == 'cutoff'
    unless entry['cutoff_reason'] == expectation
      return ['mismatch',
              "cutoff is #{entry['cutoff_reason']}, expected #{expectation}"]
    end

    ['cutoff', expectation]
  else
    ['mismatch', "unknown expectation #{expectation}"]
  end
end

def ir_method(path, symbol)
  stdout = tartan(['ir', path, '--format', 'json']).first
  methods = json_after(stdout, '[{')
  methods.find { |method| method_symbol(method) == symbol }
rescue StandardError
  nil
end

def method_symbol(method)
  owner = method['owner'].to_s
  return method['name'] if owner.empty?

  method['class_method'] ? "#{owner}.#{method['name']}" : "#{owner}##{method['name']}"
end

def audit_result(path, symbol, expectation)
  includes = ['--include', 'spec/fixtures/cruby_c', '--include', File.dirname(path)]
  stdout, stderr, _status = tartan(['c-audit', *includes, '--format', 'json', path])
  report = json_after(stdout, '{"version"')
  return ['mismatch', "c-audit produced no JSON: #{stderr.strip}"] unless report['functions'].any? do |fn|
    fn['name'] == symbol
  end

  findings = report['findings'].select { |finding| finding['function'] == symbol }
  cutoffs = report['cutoffs'].select { |cutoff| cutoff['symbol'] == symbol }
  if expectation == 'clean'
    return ['verified', 'no finding or cutoff'] if findings.empty? && cutoffs.empty?

    ['mismatch', "expected clean, saw #{findings.size} finding(s) and #{cutoffs.size} cutoff(s)"]
  elsif expectation.start_with?('finding:')
    operation = expectation.split(':', 2).last
    return ['verified', "finding #{operation}"] if findings.any? { |finding| finding['operation'] == operation }

    ['mismatch', "expected a #{operation} finding, saw #{findings.map { |f| f['operation'] }.inspect}"]
  elsif expectation.start_with?('cutoff.')
    return ['cutoff', expectation] if cutoffs.any? { |cutoff| cutoff['reason'] == expectation }

    ['mismatch', "expected cutoff #{expectation}, saw #{cutoffs.map { |c| c['reason'] }.inspect}"]
  else
    ['mismatch', "unknown expectation #{expectation}"]
  end
rescue error
  ['mismatch', "c-audit failed: #{error.message}"]
end

def tartan(args)
  stdout, stderr, status = Open3.capture3(TARTAN_BIN, *args)
  [stdout, stderr, status.exitstatus]
end

def json_after(stdout, marker)
  start = stdout.index(marker)
  raise 'no JSON payload in output' unless start

  JSON.parse(stdout[start..])
end

exit(main(ARGV))
