#!/usr/bin/env ruby
# frozen_string_literal: true

# Validates a TARTAN SARIF 2.1.0 log against the fields a SARIF consumer and
# GitHub code scanning read.  The check is structural on purpose: it needs no
# network, so CI can run it on every report without fetching a schema.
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

# Checks the invariants the SARIF 2.1.0 schema and GitHub code scanning impose
# on the shape TARTAN emits.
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
    result.concat(result_problems(run['results'], index, rule_ids))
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
    result << "#{location} has level #{item['level'].inspect}" unless LEVELS.include?(item['level'])
    text = item.dig('message', 'text')
    result << "#{location} has no message.text" unless text.is_a?(String) && !text.empty?
    result.concat(location_problems(item['locations'], location))
    result << "#{location}.properties must be an object" if item.key?('properties') && !item['properties'].is_a?(Hash)
    result
  end

  def location_problems(locations, location)
    return [] unless locations

    return ["#{location}.locations must be an array"] unless locations.is_a?(Array)

    result = []
    locations.each_with_index do |entry, index|
      uri = entry.is_a?(Hash) ? entry.dig('physicalLocation', 'artifactLocation', 'uri') : nil
      if !uri.is_a?(String) || uri.empty?
        result << "#{location}.locations[#{index}] has no artifactLocation.uri"
        next
      end
      result << "#{location}.locations[#{index}] uri #{uri} is absolute" if absolute?(uri)
      region = entry.dig('physicalLocation', 'region')
      next unless region.is_a?(Hash)

      result << "#{location}.locations[#{index}] startLine must be positive" unless positive?(region['startLine'])
      if region.key?('startColumn') && !positive?(region['startColumn'])
        result << "#{location}.locations[#{index}] startColumn must be positive"
      end
    end
    result
  end

  def absolute?(uri)
    uri.start_with?('/', 'file:') || uri.match?(%r{\A[A-Za-z]:[\\/]})
  end

  def positive?(value)
    value.is_a?(Integer) && value.positive?
  end
end

# Runs `tartan report --format sarif` and returns the status and the log text.
module Report
  module_function

  def run(tartan, paths)
    Dir.mktmpdir('tartan-sarif') do |dir|
      output = File.join(dir, 'report.sarif')
      _stdout, stderr, status = Open3.capture3(
        tartan, 'report', *paths, '--format', 'sarif', '--out', output, chdir: ROOT
      )
      raise "tartan report wrote no SARIF file (exit #{status.exitstatus}): #{stderr.strip}" unless File.file?(output)

      return [status.exitstatus, File.read(output)]
    end
  end
end

def self_test
  good = {
    '$schema' => SCHEMA,
    'version' => '2.1.0',
    'runs' => [{
      'tool' => { 'driver' => { 'name' => 'tartan', 'rules' => [
        { 'id' => 'tartan.refuted_obligation', 'shortDescription' => { 'text' => 'The obligation is false' } }
      ] } },
      'results' => [{
        'ruleId' => 'tartan.refuted_obligation',
        'level' => 'error',
        'message' => { 'text' => 'method M#f is refuted' },
        'locations' => [{ 'physicalLocation' => {
          'artifactLocation' => { 'uri' => 'lib/m.rb' },
          'region' => { 'startLine' => 3, 'startColumn' => 5 }
        } }]
      }]
    }]
  }
  problems = Validator.problems(good)
  raise "a valid log was rejected: #{problems.join('; ')}" unless problems.empty?

  cases = {
    'wrong version' => [->(doc) { doc['version'] = '2.0.0' }, 'version must be 2.1.0'],
    'missing runs' => [->(doc) { doc.delete('runs') }, 'runs must be a non-empty array'],
    'unknown rule' => [->(doc) { doc['runs'][0]['results'][0]['ruleId'] = 'nope' }, 'no matching rule'],
    'bad level' => [->(doc) { doc['runs'][0]['results'][0]['level'] = 'fatal' }, 'has level'],
    'absolute uri' => [lambda { |doc|
      doc['runs'][0]['results'][0]['locations'][0]['physicalLocation']['artifactLocation']['uri'] = '/tmp/m.rb'
    }, 'is absolute'],
    'zero line' => [lambda { |doc|
      doc['runs'][0]['results'][0]['locations'][0]['physicalLocation']['region']['startLine'] = 0
    }, 'startLine must be positive']
  }
  cases.each do |name, (mutate, expected)|
    doc = JSON.parse(JSON.generate(good))
    mutate.call(doc)
    found = Validator.problems(doc)
    raise "#{name} was not rejected" if found.empty?
    raise "#{name} reported #{found.join('; ')} instead of #{expected}" unless found.any? do |line|
      line.include?(expected)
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
      status, text = Report.run(options[:tartan], [path])
      if status > 2
        problems << "#{path}: tartan report exited #{status}"
        next
      end
      problems.concat(Validator.problems(JSON.parse(text)).map { |line| "#{path}: #{line}" })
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
