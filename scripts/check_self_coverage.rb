#!/usr/bin/env ruby
# frozen_string_literal: true

# Fail when TARTAN reads less of its own source than the recorded floor.
#
# The floor is a record, not a target: a release that reads more of its own
# source raises it with --write-baseline, and a change that reads less fails
# here instead of quietly lowering the number in the release notes.

require 'json'
require 'open3'

ROOT = ENV['TARTAN_REPO_ROOT'] || File.expand_path('..', __dir__)
Dir.chdir(ROOT)

BIN = ENV['TARTAN_BIN'] || './bin/tartan'
BASELINE = 'scripts/self_coverage.txt'
NAME = 'check_self_coverage.rb'

write = 0
ARGV.each do |arg|
  case arg
  when '--write-baseline'
    write = 1
  when '-h', '--help'
    puts "usage: #{NAME} [--write-baseline]"
    exit 0
  else
    warn "#{NAME}: unknown option #{arg}"
    exit 2
  end
end

unless File.executable?(BIN)
  warn "#{NAME}: no tartan binary at #{BIN}; build with ./scripts/with_prism.sh shards build"
  exit 2
end

stdout, = Open3.capture3(BIN, 'coverage', 'src', '--format', 'json')
raw = stdout.dup.force_encoding('UTF-8').scrub
start = raw.index('{"schema_version"')
if start.nil?
  warn "#{NAME}: tartan coverage src printed no JSON"
  exit 2
end

begin
  summary = JSON.parse(raw[start..])['summary']
rescue JSON::ParserError => error
  warn "#{NAME}: tartan coverage src printed invalid JSON: #{error.message}"
  exit 2
end

values = {
  'total_methods' => summary['total_methods'],
  'proven' => summary['proven'],
  'refuted' => summary['refuted'],
  'cutoff' => summary['cutoff']
}

if write == 1
  File.write(BASELINE, <<~TEXT)
    # Self-coverage floor for `tartan coverage src`.
    # Raise these numbers when a release reads more of its own source.
    total_methods\t#{values['total_methods']}
    proven\t#{values['proven']}
    refuted\t#{values['refuted']}
    cutoff\t#{values['cutoff']}
  TEXT
  puts "#{NAME}: wrote #{BASELINE} (#{values['proven']} proven of #{values['total_methods']})"
  exit 0
end

recorded = {}
begin
  File.readlines(BASELINE, chomp: true).each do |line|
    line = line.strip
    next if line.empty? || line.start_with?('#')

    name, _, value = line.partition("\t")
    recorded[name] = value.to_i
  end
rescue Errno::ENOENT
  warn "#{NAME}: no baseline at #{BASELINE}; run with --write-baseline"
  exit 2
end

failures = []
%w[proven total_methods].each do |name|
  next if recorded[name].nil?
  next unless values[name] < recorded[name]

  failures << "#{name} fell from #{recorded[name]} to #{values[name]}"
end
%w[refuted cutoff].each do |name|
  next if recorded[name].nil?
  next unless values[name] > recorded[name]

  failures << "#{name} rose from #{recorded[name]} to #{values[name]}"
end

failures.each { |failure| warn "#{NAME}: #{failure}" }

exit 1 unless failures.empty?

puts "#{NAME}: #{values['total_methods']} methods, #{values['proven']} proven, " \
     "#{values['refuted']} refuted, #{values['cutoff']} cutoff, ratio #{summary['proven_ratio']}"
