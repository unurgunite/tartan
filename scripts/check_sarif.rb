#!/usr/bin/env ruby
# frozen_string_literal: true

# Validates a TARTAN SARIF 2.1.0 log against the fields a SARIF consumer and
# GitHub code scanning read, and checks that rule ids, levels, locations and
# properties correspond to the diagnostics the log claims to report.
#
#   ruby scripts/check_sarif.rb --file PATH
#   ruby scripts/check_sarif.rb --report PATH... [--tartan BIN]
#   ruby scripts/check_sarif.rb --self-test
#
# Exit codes: 0 valid, 1 invalid or the report failed, 2 setup error.

require 'json'
require 'open3'
require 'optparse'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
DEFAULT_TARTAN = ENV.fetch('TARTAN_BIN', File.join(ROOT, 'bin', 'tartan'))
SCHEMA = 'https://json.schemastore.org/sarif-2.1.0.json'
LEVELS = %w[note warning error none].freeze

# Levels the rules with a fixed severity must use.
RULE_LEVELS = {
  'tartan.open_premise' => 'note',
  'tartan.premise_violated' => 'error',
  'tartan.refuted_obligation' => 'error',
  'tartan.cutoff' => 'warning',
  'tartan.declaration_missing' => 'warning',
  'lean.warning' => 'warning'
}.freeze

# Diagnostic codes that describe a cutoff entry when a report projects them to
# SARIF with the cutoff verdict.
CUTOFF_RULES = %w[
  tartan.cutoff
  tartan.search_limit_exceeded
  tartan.vacuous_goal
  tartan.tautological_premises
  tartan.unsupported_subtyping
  tartan.toolchain_error
  tartan.parse_error
  tartan.io_error
  tartan.internal_error
].freeze

SYMBOL_RULES = %w[tartan.refuted_obligation tartan.premise_violated tartan.cutoff].freeze
LOCATION_RULES = %w[tartan.premise_violated tartan.cutoff].freeze

# Checks the invariants the SARIF 2.1.0 schema and GitHub code scanning impose
# on the shape TARTAN emits, and the rule/level/location mapping the log must
# keep with its diagnostics.
module Validator
  module_function

  def problems(document)
    result = []
    return ['the log is not a JSON object'] unless document.is_a?(Hash)

    result << 'version must be 2.1.0' unless document['version'] == '2.1.0'
    result << "$schema must be #{SCHEMA}" unless document['$schema'] == SCHEMA
    runs = document['runs']
    return result << 'runs must be a non-empty array' unless runs.is_a?(Array) && !runs.empty?

    runs.each_with_index { |run, index| result.concat(run_problems(run, index)) }
    result
  end

  def run_problems(run, index)
    return ["runs[#{index}] must be an object"] unless run.is_a?(Hash)

    result = []
    driver = run.dig('tool', 'driver')
    return result << "runs[#{index}] has no tool.driver object" unless driver.is_a?(Hash)

    result << "runs[#{index}].tool.driver.name must be tartan" unless driver['name'] == 'tartan'
    rules = driver['rules']
    return result << "runs[#{index}].tool.driver.rules must be an array" unless rules.is_a?(Array)

    rule_ids = rule_problems(rules, index, result)
    results = run['results']
    result.concat(result_problems(results, index, rule_ids))
    result.concat(unused_rule_problems(results, rule_ids, index))
    result
  end

  def rule_problems(rules, index, result)
    ids = []
    rules.each_with_index do |rule, rule_index|
      location = "runs[#{index}].tool.driver.rules[#{rule_index}]"
      unless rule.is_a?(Hash) && rule['id'].is_a?(String) && !rule['id'].empty?
        result << "#{location} has no id"
        next
      end
      ids << rule['id']
      text = rule.dig('shortDescription', 'text')
      result << "#{location} has no shortDescription.text" unless text.is_a?(String) && !text.empty?
    end
    result << "runs[#{index}] has duplicate rule ids" unless ids.uniq.size == ids.size
    ids
  end

  def unused_rule_problems(results, rule_ids, index)
    return [] unless results.is_a?(Array)

    referenced = results.filter_map { |item| item.is_a?(Hash) ? item['ruleId'] : nil }
    (rule_ids - referenced).map { |id| "runs[#{index}] rule #{id} has no matching result" }
  end

  def result_problems(results, index, rule_ids)
    return ["runs[#{index}].results must be an array"] unless results.is_a?(Array)

    result = []
    results.each_with_index do |item, item_index|
      location = "runs[#{index}].results[#{item_index}]"
      unless item.is_a?(Hash)
        result << "#{location} must be an object"
        next
      end
      result.concat(result_item_problems(item, location, rule_ids))
    end
    result
  end

  def result_item_problems(item, location, rule_ids)
    result = []
    rule_id = item['ruleId']
    if !rule_id.is_a?(String) || rule_id.empty?
      result << "#{location} has no ruleId"
    elsif !rule_ids.include?(rule_id)
      result << "#{location} names ruleId #{rule_id} with no matching rule"
    end
    level = item['level']
    if LEVELS.include?(level)
      expected = expected_level(rule_id)
      if expected && level != expected
        result << "#{location} ruleId #{rule_id} requires level #{expected}, got #{level}"
      end
    else
      result << "#{location} has level #{level.inspect}"
    end
    text = item.dig('message', 'text')
    result << "#{location} has no message.text" unless text.is_a?(String) && !text.empty?
    result.concat(location_problems(item['locations'], location))
    if LOCATION_RULES.include?(rule_id) && item['locations'].nil?
      result << "#{location} ruleId #{rule_id} has no locations"
    end
    result.concat(property_problems(item, rule_id, location))
    result
  end

  def expected_level(rule_id)
    return 'warning' if rule_id.is_a?(String) && rule_id.start_with?('cutoff.')

    RULE_LEVELS[rule_id]
  end

  def location_problems(locations, location)
    return [] unless locations

    return ["#{location}.locations must be an array"] unless locations.is_a?(Array)
    return ["#{location}.locations must not be empty"] if locations.empty?

    result = []
    locations.each_with_index do |entry, index|
      unless entry.is_a?(Hash)
        result << "#{location}.locations[#{index}] must be an object"
        next
      end
      physical = entry['physicalLocation']
      unless physical.is_a?(Hash)
        result << "#{location}.locations[#{index}] has no physicalLocation object"
        next
      end
      artifact = physical['artifactLocation']
      uri = artifact.is_a?(Hash) ? artifact['uri'] : nil
      if !uri.is_a?(String) || uri.empty?
        result << "#{location}.locations[#{index}] has no artifactLocation.uri"
        next
      end
      result << "#{location}.locations[#{index}] uri #{uri} is absolute" if absolute?(uri)
      next unless physical.key?('region')

      region = physical['region']
      unless region.is_a?(Hash)
        result << "#{location}.locations[#{index}] region must be an object"
        next
      end
      result.concat(region_problems(region, "#{location}.locations[#{index}]"))
    end
    result
  end

  def region_problems(region, location)
    result = []
    result << "#{location} startLine must be positive" unless positive?(region['startLine'])
    if region.key?('startColumn') && !positive?(region['startColumn'])
      result << "#{location} startColumn must be positive"
    end
    result
  end

  def property_problems(item, rule_id, location)
    properties = item['properties']
    return ["#{location}.properties must be an object"] if item.key?('properties') && !properties.is_a?(Hash)

    properties = {} unless properties.is_a?(Hash)

    result = []
    if (SYMBOL_RULES.include?(rule_id) || rule_id.to_s.start_with?('cutoff.')) && !text?(properties['symbol'])
      result << "#{location} properties.symbol must be a non-empty string"
    end
    if rule_id == 'tartan.open_premise'
      result << "#{location} properties.contract must be a non-empty string" unless text?(properties['contract'])
      result << "#{location} properties.lean_prop must be a non-empty string" unless text?(properties['lean_prop'])
      unless text?(properties['id']) || text?(properties['premise'])
        result << "#{location} properties must name a premise id"
      end
    elsif rule_id == 'tartan.premise_violated' && !text?(properties['premise'])
      result << "#{location} properties.premise must be a non-empty string"
    end
    if properties.key?('witness') && !text?(properties['witness'])
      result << "#{location} properties.witness must be a non-empty string"
    end
    if properties.key?('hint') && !text?(properties['hint'])
      result << "#{location} properties.hint must be a non-empty string"
    end
    if properties.key?('verdict')
      result.concat(verdict_problems(properties['verdict'], rule_id, item['level'], location))
    end
    result
  end

  def verdict_problems(verdict, rule_id, level, location)
    case verdict
    when 'refuted'
      return [] if rule_id == 'tartan.refuted_obligation' && level == 'error'

      ["#{location} refuted result must use tartan.refuted_obligation at error"]
    when 'cutoff'
      return [] if cutoff_rule?(rule_id) && level == 'warning'

      ["#{location} cutoff result must use a cutoff rule at warning"]
    else
      ["#{location} properties.verdict #{verdict.inspect} is not reportable"]
    end
  end

  def cutoff_rule?(rule_id)
    rule_id.is_a?(String) && (rule_id.start_with?('cutoff.') || CUTOFF_RULES.include?(rule_id))
  end

  def text?(value)
    value.is_a?(String) && !value.empty?
  end

  def absolute?(uri)
    uri.start_with?('/', 'file:') || uri.match?(%r{\A[A-Za-z]:[\\/]})
  end

  def positive?(value)
    value.is_a?(Integer) && value.positive?
  end
end

# Checks a SARIF log against the JSON audit report it was generated from, so
# rule ids, levels, locations, messages and run properties cannot drift apart.
module ReportCheck
  module_function

  def problems(report, sarif)
    result = []
    return result << 'the report is not a JSON object' unless report.is_a?(Hash)

    entries = report['entries']
    return result << 'report entries must be an array' unless entries.is_a?(Array)

    run = first_run(sarif)
    return result << 'SARIF run must be an object' unless run

    result.concat(summary_problems(report, run['properties']))
    results = run['results']
    return result << 'SARIF results must be an array' unless results.is_a?(Array)

    expected = expected_results(entries, result)
    if expected.size != results.size
      result << "SARIF has #{results.size} results but the report expects #{expected.size}"
      return result
    end
    expected.each_with_index do |want, index|
      result.concat(compare_result(want, results[index], "runs[0].results[#{index}]"))
    end
    result
  end

  def first_run(sarif)
    runs = sarif.is_a?(Hash) ? sarif['runs'] : nil
    return unless runs.is_a?(Array) && !runs.empty?

    run = runs.first
    run.is_a?(Hash) ? run : nil
  end

  def summary_problems(report, properties)
    summary = report['summary']
    return ['report has no summary object'] unless summary.is_a?(Hash)
    return ['SARIF run has no properties object'] unless properties.is_a?(Hash)

    expected = {
      'schema_version' => report['version'].to_s,
      'total_methods' => summary['methods'].to_s,
      'proven' => summary['proven'].to_s,
      'conditional' => summary['conditional'].to_s,
      'refuted' => summary['refuted'].to_s,
      'cutoff' => summary['cutoff'].to_s
    }
    expected.filter_map do |key, value|
      actual = properties[key]
      "SARIF run properties.#{key} #{actual.inspect} does not match #{value.inspect}" unless actual == value
    end
  end

  def expected_results(entries, result)
    expected = []
    entries.each_with_index do |entry, index|
      unless entry.is_a?(Hash)
        result << "report entries[#{index}] must be an object"
        next
      end
      verdict = entry['verdict']
      if %w[refuted cutoff].include?(verdict)
        expected << expected_entry_result(entry)
      elsif !%w[proven conditional].include?(verdict)
        result << "report entries[#{index}] has unknown verdict #{verdict.inspect}"
      end
      hypotheses = entry['hypotheses']
      next unless hypotheses.is_a?(Array)

      hypotheses.each_with_index do |hypothesis, hypothesis_index|
        unless hypothesis.is_a?(Hash)
          result << "report entries[#{index}].hypotheses[#{hypothesis_index}] must be an object"
          next
        end
        expected << expected_premise_result(entry, hypothesis)
      end
    end
    expected
  end

  def expected_entry_result(entry)
    properties = { 'symbol' => entry['symbol'], 'verdict' => entry['verdict'] }
    properties['witness'] = entry['witness'] if entry['witness']
    {
      'ruleId' => entry['code'] || 'tartan.cutoff',
      'level' => entry['verdict'] == 'cutoff' ? 'warning' : 'error',
      'message' => entry['message'] || "#{entry['symbol']} is #{entry['verdict']}",
      'file' => entry['file'],
      'line' => entry['line'],
      'column' => entry['column'],
      'properties' => properties
    }
  end

  def expected_premise_result(entry, hypothesis)
    {
      'ruleId' => 'tartan.open_premise',
      'level' => 'note',
      'message' => "#{entry['symbol']} assumes #{hypothesis['symbol']}: #{hypothesis['contract']}",
      'file' => entry['file'],
      'line' => entry['line'],
      'column' => entry['column'],
      'properties' => {
        'symbol' => entry['symbol'],
        'premise' => hypothesis['id'],
        'contract' => hypothesis['contract'],
        'lean_prop' => hypothesis['lean_prop']
      }
    }
  end

  def compare_result(want, actual, location)
    return ["#{location} must be an object"] unless actual.is_a?(Hash)

    result = []
    unless actual['ruleId'] == want['ruleId']
      result << "#{location} ruleId #{actual['ruleId'].inspect} does not match #{want['ruleId'].inspect}"
    end
    unless actual['level'] == want['level']
      result << "#{location} level #{actual['level'].inspect} does not match #{want['level'].inspect}"
    end
    message = actual.dig('message', 'text')
    unless message == want['message']
      result << "#{location} message #{message.inspect} does not match #{want['message'].inspect}"
    end
    result.concat(compare_location(want, actual, location))
    unless actual['properties'] == want['properties']
      result << "#{location} properties #{actual['properties'].inspect} do not match #{want['properties'].inspect}"
    end
    result
  end

  def compare_location(want, actual, location)
    want_file = want['file']
    locations = actual['locations']
    if want_file.nil?
      return ["#{location} has a location but the report entry has no file"] if locations

      return []
    end
    return ["#{location} has no location for #{want_file}"] unless locations.is_a?(Array) && !locations.empty?

    entry = locations.first
    physical = entry.is_a?(Hash) ? entry['physicalLocation'] : nil
    artifact = physical.is_a?(Hash) ? physical['artifactLocation'] : nil
    uri = artifact.is_a?(Hash) ? artifact['uri'] : nil
    result = []
    result << "#{location} location uri #{uri.inspect} does not match #{want_file.inspect}" unless uri == want_file
    want_line = want['line']
    region = physical.is_a?(Hash) ? physical['region'] : nil
    if want_line.nil?
      result << "#{location} has a region but the report entry has no line" if region
      return result
    end
    return result << "#{location} has no region for line #{want_line}" unless region.is_a?(Hash)

    start_line = region['startLine']
    start_column = region['startColumn']
    unless start_line == want_line
      result << "#{location} startLine #{start_line.inspect} does not match #{want_line.inspect}"
    end
    want_column = want['column'] || 1
    unless start_column == want_column
      result << "#{location} startColumn #{start_column.inspect} does not match #{want_column.inspect}"
    end
    result
  end
end

# Runs `tartan report` in both formats and returns the status, the SARIF log
# and the JSON report it must agree with.
module Report
  module_function

  def run(tartan, paths)
    Dir.mktmpdir('tartan-sarif') do |dir|
      sarif_path = File.join(dir, 'report.sarif')
      json_path = File.join(dir, 'report.json')
      status = write_report(tartan, paths, 'sarif', sarif_path)
      write_report(tartan, paths, 'json', json_path)
      return [status, File.read(sarif_path), File.read(json_path)]
    end
  end

  def write_report(tartan, paths, format, output)
    _stdout, stderr, status = Open3.capture3(
      tartan, 'report', *paths, '--format', format, '--out', output, chdir: ROOT
    )
    raise "tartan report wrote no #{format} file (exit #{status.exitstatus}): #{stderr.strip}" unless File.file?(output)

    status.exitstatus
  end
end

def self_test
  copy = ->(value) { JSON.parse(JSON.generate(value)) }
  good = good_sarif
  report = good_report
  problems = Validator.problems(good)
  raise "a valid log was rejected: #{problems.join('; ')}" unless problems.empty?

  report_problems = ReportCheck.problems(report, good)
  raise "a valid report was rejected: #{report_problems.join('; ')}" unless report_problems.empty?

  cases = {
    'wrong version' => [->(doc) { doc['version'] = '2.0.0' }, 'version must be 2.1.0'],
    'missing runs' => [->(doc) { doc.delete('runs') }, 'runs must be a non-empty array'],
    'unknown rule' => [->(doc) { doc['runs'][0]['results'][0]['ruleId'] = 'nope' }, 'no matching rule'],
    'missing ruleId' => [->(doc) { doc['runs'][0]['results'][0].delete('ruleId') }, 'has no ruleId'],
    'unused rule' => [lambda { |doc|
      doc['runs'][0]['tool']['driver']['rules'] << { 'id' => 'lean.error', 'shortDescription' => { 'text' => 'error' } }
    }, 'has no matching result'],
    'bad level' => [->(doc) { doc['runs'][0]['results'][0]['level'] = 'fatal' }, 'has level'],
    'rule level' => [->(doc) { doc['runs'][0]['results'][0]['level'] = 'error' }, 'requires level note'],
    'absolute uri' => [lambda { |doc|
      doc['runs'][0]['results'][0]['locations'][0]['physicalLocation']['artifactLocation']['uri'] = '/tmp/m.rb'
    }, 'is absolute'],
    'zero line' => [lambda { |doc|
      doc['runs'][0]['results'][0]['locations'][0]['physicalLocation']['region']['startLine'] = 0
    }, 'startLine must be positive'],
    'zero column' => [lambda { |doc|
      doc['runs'][0]['results'][0]['locations'][0]['physicalLocation']['region']['startColumn'] = 0
    }, 'startColumn must be positive'],
    'missing message' => [->(doc) { doc['runs'][0]['results'][0]['message'] = {} }, 'has no message.text'],
    'empty locations' => [->(doc) { doc['runs'][0]['results'][0]['locations'] = [] }, 'must not be empty'],
    'bad locations' => [->(doc) { doc['runs'][0]['results'][0]['locations'] = 'here' }, 'must be an array'],
    'location entry' => [->(doc) { doc['runs'][0]['results'][0]['locations'] = [1] }, 'must be an object'],
    'physical location' => [->(doc) { doc['runs'][0]['results'][0]['locations'] = [{}] }, 'has no physicalLocation'],
    'missing uri' => [lambda { |doc|
      doc['runs'][0]['results'][0]['locations'][0]['physicalLocation'].delete('artifactLocation')
    }, 'has no artifactLocation.uri'],
    'bad region' => [lambda { |doc|
      doc['runs'][0]['results'][0]['locations'][0]['physicalLocation']['region'] = 'bad'
    }, 'region must be an object'],
    'missing cutoff locations' => [lambda { |doc|
      result = doc['runs'][0]['results'][2]
      result['ruleId'] = 'tartan.cutoff'
      result.delete('locations')
    }, 'has no locations'],
    'bad properties' => [lambda { |doc|
      doc['runs'][0]['results'][0]['properties'] = 'bad'
    }, 'properties must be an object'],
    'missing symbol' => [lambda { |doc|
      doc['runs'][0]['results'][1]['properties'].delete('symbol')
    }, 'properties.symbol'],
    'missing contract' => [lambda { |doc|
      doc['runs'][0]['results'][0]['properties'].delete('contract')
    }, 'properties.contract'],
    'missing premise id' => [lambda { |doc|
      doc['runs'][0]['results'][0]['properties'].delete('premise')
    }, 'must name a premise id'],
    'empty witness' => [lambda { |doc|
      doc['runs'][0]['results'][1]['properties']['witness'] = ''
    }, 'properties.witness'],
    'empty hint' => [lambda { |doc|
      doc['runs'][0]['results'][2]['properties']['hint'] = ''
    }, 'properties.hint'],
    'refuted verdict rule' => [lambda { |doc|
      doc['runs'][0]['results'][2]['properties']['verdict'] = 'refuted'
    }, 'refuted result must use'],
    'cutoff verdict rule' => [lambda { |doc|
      result = doc['runs'][0]['results'][1]
      result['properties']['verdict'] = 'cutoff'
    }, 'cutoff result must use'],
    'unknown verdict' => [lambda { |doc|
      doc['runs'][0]['results'][1]['properties']['verdict'] = 'maybe'
    }, 'is not reportable']
  }
  cases.each do |name, (mutate, expected)|
    doc = copy.call(good)
    mutate.call(doc)
    found = Validator.problems(doc)
    raise "#{name} was not rejected" if found.empty?
    unless found.any? { |line| line.include?(expected) }
      raise "#{name} reported #{found.join('; ')} instead of #{expected}"
    end
  end

  no_region = copy.call(good)
  no_region['runs'][0]['results'][2]['locations'][0]['physicalLocation'].delete('region')
  raise 'a location without a region was rejected' unless Validator.problems(no_region).empty?

  report_cases = {
    'rule mismatch' => [lambda { |s, _r|
      s['runs'][0]['results'][1]['ruleId'] = 'cutoff.missing_contract'
    }, 'ruleId'],
    'level mismatch' => [lambda { |s, _r|
      s['runs'][0]['results'][1]['level'] = 'warning'
    }, 'level'],
    'message mismatch' => [lambda { |s, _r|
      s['runs'][0]['results'][1]['message']['text'] = 'different'
    }, 'message'],
    'line mismatch' => [lambda { |s, _r|
      s['runs'][0]['results'][1]['locations'][0]['physicalLocation']['region']['startLine'] = 99
    }, 'startLine'],
    'column mismatch' => [lambda { |s, _r|
      s['runs'][0]['results'][1]['locations'][0]['physicalLocation']['region']['startColumn'] = 99
    }, 'startColumn'],
    'properties mismatch' => [lambda { |s, _r|
      s['runs'][0]['results'][1]['properties'].delete('witness')
    }, 'properties'],
    'summary mismatch' => [lambda { |s, _r|
      s['runs'][0]['properties']['proven'] = '0'
    }, 'properties.proven'],
    'result count' => [lambda { |s, _r|
      s['runs'][0]['results'].pop
    }, 'results but the report expects'],
    'missing location' => [lambda { |s, _r|
      s['runs'][0]['results'][1].delete('locations')
    }, 'has no location'],
    'uri mismatch' => [lambda { |s, _r|
      s['runs'][0]['results'][1]['locations'][0]['physicalLocation']['artifactLocation']['uri'] = 'lib/other.rb'
    }, 'location uri'],
    'region missing' => [lambda { |s, _r|
      s['runs'][0]['results'][1]['locations'][0]['physicalLocation'].delete('region')
    }, 'has no region'],
    'unknown verdict' => [lambda { |_s, r|
      r['entries'][0]['verdict'] = 'maybe'
    }, 'unknown verdict'],
    'entry object' => [lambda { |_s, r|
      r['entries'] << 'bad'
    }, 'must be an object'],
    'hypothesis object' => [lambda { |_s, r|
      r['entries'][1]['hypotheses'] << 'bad'
    }, 'must be an object'],
    'no summary' => [lambda { |_s, r|
      r.delete('summary')
    }, 'no summary object'],
    'no properties' => [lambda { |s, _r|
      s['runs'][0].delete('properties')
    }, 'no properties object'],
    'no entries' => [lambda { |_s, r|
      r.delete('entries')
    }, 'entries must be an array'],
    'no runs' => [lambda { |s, _r|
      s['runs'] = []
    }, 'SARIF run must be an object'],
    'bad results' => [lambda { |s, _r|
      s['runs'][0]['results'] = {}
    }, 'results must be an array'],
    'result object' => [lambda { |s, _r|
      s['runs'][0]['results'][0] = 'bad'
    }, 'must be an object'],
    'report object' => [->(_s, _r) {}, 'the report is not a JSON object']
  }
  report_cases.each do |name, (mutate, expected)|
    sarif_doc = copy.call(good)
    report_doc = copy.call(report)
    if name == 'report object'
      found = ReportCheck.problems([], sarif_doc)
    else
      mutate.call(sarif_doc, report_doc)
      found = ReportCheck.problems(report_doc, sarif_doc)
    end
    raise "#{name} was not rejected" if found.empty?
    unless found.any? { |line| line.include?(expected) }
      raise "#{name} reported #{found.join('; ')} instead of #{expected}"
    end
  end

  Dir.mktmpdir('tartan-sarif-self-test') do |dir|
    good_path = File.join(dir, 'good.sarif')
    bad_path = File.join(dir, 'bad.sarif')
    File.write(good_path, JSON.generate(good))
    File.write(bad_path, JSON.generate(good.merge('version' => '1.0')))
    raise 'valid file was rejected' unless validate_file(good_path).empty?
    raise 'invalid file was accepted' if validate_file(bad_path).empty?
  end
  puts 'check-sarif self-test: ok'
  0
rescue StandardError => error
  warn "check-sarif self-test: #{error.message}"
  1
end

def good_sarif
  {
    '$schema' => SCHEMA,
    'version' => '2.1.0',
    'runs' => [{
      'tool' => { 'driver' => { 'name' => 'tartan', 'rules' => [
        { 'id' => 'cutoff.missing_contract', 'shortDescription' => { 'text' => 'A call has no declared signature' } },
        { 'id' => 'tartan.open_premise', 'shortDescription' => { 'text' => 'A premise the run could not discharge' } },
        { 'id' => 'tartan.refuted_obligation', 'shortDescription' => { 'text' => 'The obligation is false' } }
      ] } },
      'properties' => {
        'schema_version' => '1', 'total_methods' => '4', 'proven' => '1',
        'conditional' => '1', 'refuted' => '1', 'cutoff' => '1'
      },
      'results' => [
        { 'ruleId' => 'tartan.open_premise', 'level' => 'note',
          'message' => { 'text' => 'M#maybe assumes helper: helper -> Tartan.Ty.stringTy' },
          'locations' => [{ 'physicalLocation' => {
            'artifactLocation' => { 'uri' => 'lib/m.rb' },
            'region' => { 'startLine' => 2, 'startColumn' => 1 }
          } }],
          'properties' => {
            'symbol' => 'M#maybe', 'premise' => 'hyp:1',
            'contract' => 'helper -> Tartan.Ty.stringTy',
            'lean_prop' => 'Tartan.CallTyping "helper" (Tartan.Ty.stringTy)'
          } },
        { 'ruleId' => 'tartan.refuted_obligation', 'level' => 'error',
          'message' => { 'text' => 'string is not below int' },
          'locations' => [{ 'physicalLocation' => {
            'artifactLocation' => { 'uri' => 'lib/m.rb' },
            'region' => { 'startLine' => 3, 'startColumn' => 5 }
          } }],
          'properties' => {
            'symbol' => 'M#bad', 'verdict' => 'refuted',
            'witness' => '1 : Tartan.Ty.intTy is not a Tartan.Ty.stringTy'
          } },
        { 'ruleId' => 'cutoff.missing_contract', 'level' => 'warning',
          'message' => { 'text' => 'method M#slow was cut off' },
          'locations' => [{ 'physicalLocation' => {
            'artifactLocation' => { 'uri' => 'lib/m.rb' },
            'region' => { 'startLine' => 8, 'startColumn' => 2 }
          } }],
          'properties' => { 'symbol' => 'M#slow', 'verdict' => 'cutoff' } }
      ]
    }]
  }
end

def good_report
  {
    'version' => 1,
    'summary' => { 'methods' => 4, 'proven' => 1, 'conditional' => 1, 'refuted' => 1, 'cutoff' => 1 },
    'entries' => [
      { 'file' => 'lib/m.rb', 'line' => 1, 'column' => 1, 'symbol' => 'M#ok', 'verdict' => 'proven',
        'code' => nil, 'message' => nil, 'witness' => nil, 'hypotheses' => [] },
      { 'file' => 'lib/m.rb', 'line' => 2, 'column' => 1, 'symbol' => 'M#maybe', 'verdict' => 'conditional',
        'code' => nil, 'message' => nil, 'witness' => nil,
        'hypotheses' => [{
          'id' => 'hyp:1', 'provider' => 'ruby', 'symbol' => 'helper',
          'contract' => 'helper -> Tartan.Ty.stringTy',
          'lean_prop' => 'Tartan.CallTyping "helper" (Tartan.Ty.stringTy)'
        }] },
      { 'file' => 'lib/m.rb', 'line' => 3, 'column' => 5, 'symbol' => 'M#bad', 'verdict' => 'refuted',
        'code' => 'tartan.refuted_obligation', 'message' => 'string is not below int',
        'witness' => '1 : Tartan.Ty.intTy is not a Tartan.Ty.stringTy', 'hypotheses' => [] },
      { 'file' => 'lib/m.rb', 'line' => 8, 'column' => 2, 'symbol' => 'M#slow', 'verdict' => 'cutoff',
        'code' => 'cutoff.missing_contract', 'message' => 'method M#slow was cut off',
        'witness' => nil, 'hypotheses' => [] }
    ]
  }
end

def validate_file(path)
  Validator.problems(JSON.parse(File.read(path)))
rescue JSON::ParserError, Errno::ENOENT => error
  ["could not read #{path}: #{error.message}"]
end

def parse_options(argv)
  options = { files: [], report: [], tartan: DEFAULT_TARTAN, self_test: false }
  parser = OptionParser.new do |opts|
    opts.banner = 'usage: check_sarif.rb --file PATH | --report PATH... [--tartan BIN] | --self-test'
    opts.on('--file PATH', 'Validate an existing SARIF log') { |value| options[:files] << value }
    opts.on('--report PATH', 'Run tartan report --format sarif on PATH and validate it') do |value|
      options[:report] << value
    end
    opts.on('--tartan PATH', 'tartan binary (default bin/tartan)') { |value| options[:tartan] = value }
    opts.on('--self-test', 'Exercise the validator on good and bad logs') { options[:self_test] = true }
    opts.on('-h', '--help', 'Show this help') do
      puts opts
      exit 0
    end
  end
  parser.parse!(argv)
  options
rescue OptionParser::InvalidOption, OptionParser::MissingArgument, OptionParser::InvalidArgument => error
  warn "check-sarif: #{error.message}"
  exit 2
end

if $PROGRAM_NAME == __FILE__
  begin
    options = parse_options(ARGV)
    exit self_test if options[:self_test]

    if options[:files].empty? && options[:report].empty?
      warn 'check-sarif: pass --file, --report or --self-test'
      exit 2
    end

    problems = []
    options[:files].each { |path| problems.concat(validate_file(path).map { |line| "#{path}: #{line}" }) }
    options[:report].each do |path|
      status, text, report_text = Report.run(options[:tartan], [path])
      if status > 2
        problems << "#{path}: tartan report exited #{status}"
        next
      end
      document = JSON.parse(text)
      report = JSON.parse(report_text)
      problems.concat(Validator.problems(document).map { |line| "#{path}: #{line}" })
      problems.concat(ReportCheck.problems(report, document).map { |line| "#{path}: #{line}" })
    rescue StandardError => error
      problems << "#{path}: #{error.message}"
    end

    if problems.empty?
      puts 'sarif: valid'
      exit 0
    end
    problems.first(20).each { |line| warn "sarif: #{line}" }
    warn "sarif: #{problems.size} problem(s)" if problems.size > 20
    exit 1
  rescue StandardError => error
    warn "check-sarif: #{error.message}"
    exit 2
  end
end
