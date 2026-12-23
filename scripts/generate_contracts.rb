#!/usr/bin/env ruby
# frozen_string_literal: true

# Regenerates contracts/<language>/core.json and provenance.json from the
# pinned core.rbs sources plus an explicit override list.  The --check mode
# compares the generated text with the committed files and exits 1 on drift.
require 'digest'
require 'json'

ROOT = File.expand_path('..', __dir__)
LANGUAGES = %w[ruby crystal].freeze

define_method(:sha256, lambda do |text|
  Digest::SHA256.hexdigest(text)
end)

define_method(:parse_source, lambda do |path|
  entries = []
  owner = nil
  File.read(path).each_line.with_index(1) do |line, number|
    text = line.strip
    next if text.empty? || text.start_with?('#')

    if (match = /\Aclass\s+([A-Za-z_][A-Za-z0-9_:]*)\z/.match(text))
      owner = match[1]
    elsif text == 'end'
      owner = nil
    elsif (match = /\Adef\s+([^\s:]+):\s*\((.*)\)\s*->\s*(.+)\z/.match(text))
      raise "#{path}:#{number}: def outside a class" unless owner

      args = match[2].strip
      params = if args.empty?
                 []
               else
                 args.split(',').map do |part|
                   type = part.strip.sub(/\s+arg\d+\z/, '')
                   raise "#{path}:#{number}: unnamed parameter type" if type.empty?

                   type
                 end
               end
      entries << {
        'receiver' => owner, 'method' => match[1], 'arity' => params.size,
        'params' => params, 'return_type' => match[3].strip,
        'purity' => 'pure', 'trust' => 'axiom_tcb'
      }
    else
      raise "#{path}:#{number}: unsupported source line: #{text}"
    end
  end
  entries
end)

define_method(:load_overrides, lambda do |path|
  return [] unless File.exist?(path)

  document = JSON.parse(File.read(path))
  raise "#{path}: schema_version must be 1" unless document['schema_version'] == 1

  list = document['overrides']
  raise "#{path}: overrides must be an array" unless list.is_a?(Array)

  list.each do |item|
    %w[receiver method arity reason].each do |key|
      raise "#{path}: override is missing #{key}" if item[key].nil? || item[key].to_s.empty?
    end
  end
  list
end)

define_method(:apply_overrides, lambda do |entries, overrides, path|
  index = {}
  entries.each { |entry| index[[entry['receiver'], entry['method'], entry['arity']]] = entry }
  applied = []
  overrides.each do |item|
    key = [item['receiver'], item['method'], item['arity']]
    entry = index[key]
    raise "#{path}: override names an unknown entry #{key.join(' ')}" unless entry

    entry['return_type'] = item['return_type'] if item.key?('return_type')
    entry['params'] = item['params'] if item.key?('params')
    entry['arity'] = entry['params'].size if item.key?('params')
    applied << {
      'receiver' => item['receiver'], 'method' => item['method'], 'arity' => entry['arity'],
      'reason' => item['reason']
    }
  end
  applied
end)

define_method(:generate, lambda do |language|
  dir = File.join(ROOT, 'contracts', language)
  core_path = File.join(dir, 'core.json')
  source_path = File.join(dir, 'core.rbs')
  overrides_path = File.join(dir, 'overrides.json')
  existing = JSON.parse(File.read(core_path))
  source = File.read(source_path)
  overrides_text = File.exist?(overrides_path) ? File.read(overrides_path) : ''
  entries = parse_source(source_path)
  overrides = load_overrides(overrides_path)
  applied = apply_overrides(entries, overrides, overrides_path)
  entries.sort_by! { |entry| [entry['receiver'], entry['method'], entry['arity']] }
  document = {
    'schema_version' => existing['schema_version'], 'namespace' => existing['namespace'],
    'contract_set_version' => existing['contract_set_version'],
    'target_runtime' => existing['target_runtime'], 'entries' => entries
  }
  json = "#{JSON.pretty_generate(document).gsub(/\[\s*\]/, '[]')}\n"
  provenance = {
    'schema_version' => 1, 'language' => language,
    'source' => "contracts/#{language}/core.rbs",
    'source_version' => source[/^# source_version: (.+)$/, 1],
    'runtime_tag' => source[/^# runtime_tag: (.+)$/, 1],
    'source_sha256' => sha256(source),
    'overrides_sha256' => overrides_text.empty? ? nil : sha256(overrides_text),
    'override_count' => applied.size,
    'contract_set_version' => existing['contract_set_version'],
    'generated_sha256' => sha256(json)
  }
  [core_path, json, File.join(dir, 'provenance.json'), "#{JSON.pretty_generate(provenance)}\n"]
end)

check = ARGV.include?('--check')
unknown = ARGV.reject { |arg| arg == '--check' }
unless unknown.empty?
  warn "generate_contracts.rb: unknown option #{unknown.first}"
  exit 2
end
status = 0
LANGUAGES.each do |language|
  core_path, json, provenance_path, provenance = generate(language)
  if check
    if File.read(core_path) != json
      warn "contracts source drift: #{core_path} does not match contracts/#{language}/core.rbs; " \
           'run ruby scripts/generate_contracts.rb'
      status = 1
    end
    if !File.exist?(provenance_path) || File.read(provenance_path) != provenance
      warn "contracts source drift: #{provenance_path} is stale; run ruby scripts/generate_contracts.rb"
      status = 1
    end
  else
    File.write(core_path, json)
    File.write(provenance_path, provenance)
    puts "wrote #{core_path} (#{JSON.parse(json)['entries'].size} entries)"
  end
end
exit status
