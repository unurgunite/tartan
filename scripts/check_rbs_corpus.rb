#!/usr/bin/env ruby
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'net/http'
require 'open3'
require 'pathname'
require 'rubygems/package'
require 'tmpdir'
require 'uri'

# Converts a pinned set of real gem signature files into declarations documents
# and ratchets how many signatures convert, how many diagnostics they produce and
# how many files fail outright. The gem archives are fetched into a local cache
# and never committed.

TARTAN_BIN = ENV['TARTAN_BIN'] || 'bin/tartan'
GEM_CACHE = ENV['TARTAN_GEM_CACHE'] || File.join(Dir.home || Dir.tmpdir, '.cache', 'tartan', 'gems')
BASELINE = File.expand_path('rbs_corpus.txt', __dir__)

CORPUS = [
  {
    name: 'rbs',
    version: '4.3.0',
    sha256: 'b8d2b93b10b13599251ffc47545773b10856ca42be83b1339c743e28ed4c9ee0',
    files: [
      'core/io.rbs',
      'core/struct.rbs',
      'stdlib/date/0/date.rbs'
    ]
  },
  {
    name: 'bigdecimal',
    version: '4.1.2',
    sha256: '53d217666027eab4280346fba98e7d5b66baaae1b9c3c1c0ffe89d48188a3fbd',
    files: ['sig/big_decimal_util.rbs']
  },
  {
    name: 'prime',
    version: '0.1.4',
    sha256: '4d755ebf7c2994a6f3a3fee0d072063be3fff2d4042ebff6cd5eebd4747a225e',
    files: ['sig/prime.rbs']
  },
  {
    name: 'multi_xml',
    version: '0.9.1',
    sha256: '7ce766b59c17241ed62976caeae1fae9b2431b263398c35396239a68c4a64e57',
    files: ['sig/multi_xml.rbs']
  },
  {
    name: 'prism',
    version: '1.6.0',
    sha256: 'bfc0281a81718c4872346bc858dc84abd3a60cae78336c65ad35c8fbff641c6b',
    files: [
      'rbi/prism/parse_result.rbi',
      'rbi/prism/reflection.rbi',
      'rbi/prism/node_ext.rbi'
    ]
  }
].freeze

define_method(:sha256_of, lambda do |path|
  Digest::SHA256.file(path).hexdigest
end)

define_method(:download, lambda do |url, destination, redirects = 3|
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
end)

define_method(:archive_path, lambda do |gem|
  File.join(GEM_CACHE, "#{gem[:name]}-#{gem[:version]}.gem")
end)

define_method(:unpacked_dir, lambda do |gem|
  File.join(GEM_CACHE, "#{gem[:name]}-#{gem[:version]}")
end)

define_method(:ensure_gem, lambda do |gem, fetch|
  dir = unpacked_dir(gem)
  archive = archive_path(gem)
  return verify_archive(gem, archive) if File.directory?(dir)

  unless fetch
    abort "rbs_corpus: no unpacked #{gem[:name]}-#{gem[:version]} at #{dir}; pass --fetch to download pinned gems"
  end

  fetch_gem(gem, archive)
  verify_archive(gem, archive)
  Gem::Package.new(archive).extract_files(dir)
end)

define_method(:verify_archive, lambda do |gem, archive|
  return unless File.file?(archive)

  actual = sha256_of(archive)
  return if actual == gem[:sha256]

  abort "rbs_corpus: #{gem[:name]}-#{gem[:version]}.gem has sha256 #{actual}, expected #{gem[:sha256]}"
end)

define_method(:fetch_gem, lambda do |gem, archive|
  FileUtils.mkdir_p(GEM_CACHE)
  return if File.file?(archive)

  download("https://rubygems.org/gems/#{gem[:name]}-#{gem[:version]}.gem", archive)
end)

define_method(:run_tartan, lambda do |bin, source, output|
  _stdout, stderr, status = Open3.capture3(bin, 'declarations', '-o', output, source)
  [status.exitstatus, stderr]
end)

define_method(:convert_corpus, lambda do |bin, fetch|
  counters = { gems: 0, files: 0, converted: 0, diagnosed: 0, failed: 0 }
  failures = []
  CORPUS.each { |gem| convert_gem(bin, gem, fetch, counters, failures) }
  [counters, failures]
end)

define_method(:convert_gem, lambda do |bin, gem, fetch, counters, failures|
  ensure_gem(gem, fetch)
  counters[:gems] += 1
  gem[:files].each do |relative|
    counters[:files] += 1
    outcome = convert_file(bin, gem, relative)
    apply_outcome(outcome, counters, failures, "#{gem[:name]}-#{gem[:version]}/#{relative}")
  end
end)

define_method(:convert_file, lambda do |bin, gem, relative|
  source = File.join(unpacked_dir(gem), relative)
  abort "rbs_corpus: missing #{source} in the unpacked gem" unless File.file?(source)

  Dir.mktmpdir('rbs-corpus') { |tmp| convert_in_tmp(bin, source, tmp) }
end)

define_method(:convert_in_tmp, lambda do |bin, source, tmp|
  output = File.join(tmp, 'declarations.json')
  status, stderr = run_tartan(bin, source, output)
  diagnostics = stderr.lines.map(&:strip).reject(&:empty?)
  return failed_outcome(diagnostics.join('; ')) if status == 2 || !File.file?(output)

  document = JSON.parse(File.read(output))
  return failed_outcome('document is not schema_version 1') unless valid_document?(document)

  acceptance(bin, tmp, output, diagnostics, status)
end)

define_method(:valid_document?, lambda do |document|
  document['schema_version'] == 1 && document['methods'].is_a?(Array)
end)

define_method(:acceptance, lambda do |bin, tmp, output, diagnostics, status|
  probe = File.join(tmp, 'probe.rb')
  File.write(probe, "class AcceptanceProbe\nend\n")
  _out, ir_err, ir_status = Open3.capture3(bin, 'ir', probe, '--declarations', output, '--format', 'json')
  return failed_outcome("tartan ir rejected the document (#{ir_err.strip})") unless ir_status.exitstatus.zero?

  { converted: JSON.parse(File.read(output))['methods'].size, diagnosed: status == 1 ? diagnostics.size : 0 }
end)

define_method(:failed_outcome, lambda do |message|
  { failure: message }
end)

define_method(:apply_outcome, lambda do |outcome, counters, failures, label|
  if outcome[:failure]
    counters[:failed] += 1
    failures << "#{label}: #{outcome[:failure]}"
  else
    counters[:converted] += outcome[:converted]
    counters[:diagnosed] += outcome[:diagnosed]
  end
end)

define_method(:read_baseline, lambda do |path|
  rows = {}
  File.readlines(path).each do |line|
    stripped = line.strip
    next if stripped.empty? || stripped.start_with?('#')

    key, value = stripped.split("\t", 2)
    rows[key] = value.to_i if key && value
  end
  rows
end)

define_method(:write_baseline, lambda do |path, counters|
  lines = [
    '# RBS/RBI corpus agreement baseline: pinned gem signatures converted by scripts/check_rbs_corpus.rb.',
    '# The gems are fetched into ~/.cache/tartan/gems and never committed.',
    '# converted may not fall; diagnosed, failed and files may not rise or change.'
  ]
  %w[gems files converted diagnosed failed].each do |key|
    lines << "#{key}\t#{counters[key.to_sym]}"
  end
  File.write(path, "#{lines.join("\n")}\n")
end)

define_method(:regressions, lambda do |baseline, counters|
  problems = []
  problems << changed_problem(baseline, counters, 'files') if baseline.key?('files')
  problems << moved_problem(baseline, counters, 'converted', :<, 'fell')
  problems << moved_problem(baseline, counters, 'diagnosed', :>, 'rose')
  problems << moved_problem(baseline, counters, 'failed', :>, 'rose')
  problems.compact
end)

define_method(:changed_problem, lambda do |baseline, counters, key|
  return nil if baseline[key] == counters[key.to_sym]

  "#{key} changed from #{baseline[key]} to #{counters[key.to_sym]}"
end)

define_method(:moved_problem, lambda do |baseline, counters, key, direction, verb|
  return nil unless baseline.key?(key)

  before = baseline[key]
  after = counters[key.to_sym]
  return nil unless after.public_send(direction, before)

  "#{key} #{verb} from #{before} to #{after}"
end)

define_method(:self_test, lambda do
  baseline = { 'gems' => 5, 'files' => 9, 'converted' => 100, 'diagnosed' => 10, 'failed' => 0 }
  problems = self_test_problems(baseline)
  problems.concat(self_test_round_trip)
  unless problems.empty?
    warn "rbs_corpus self-test failed: #{problems.join(', ')}"
    exit 1
  end
  puts 'rbs_corpus self-test: converted drop, diagnosed rise and failure rise caught'
end)

define_method(:self_test_problems, lambda do |baseline|
  problems = []
  check_self_test_case(problems, baseline, { gems: 5, files: 9, converted: 99, diagnosed: 10, failed: 0 },
                       'converted drop', 'converted fell')
  check_self_test_case(problems, baseline, { gems: 5, files: 9, converted: 100, diagnosed: 11, failed: 0 },
                       'diagnosed rise', 'diagnosed rose')
  check_self_test_case(problems, baseline, { gems: 5, files: 9, converted: 100, diagnosed: 10, failed: 1 },
                       'failure rise', 'failed rose')
  problems
end)

define_method(:check_self_test_case, lambda do |problems, baseline, counters, label, expected|
  found = regressions(baseline, counters).any? { |line| line.include?(expected) }
  problems << label unless found
end)

define_method(:self_test_round_trip, lambda do
  Dir.mktmpdir('rbs-corpus-self-test') do |dir|
    path = File.join(dir, 'baseline.txt')
    write_baseline(path, { gems: 5, files: 9, converted: 100, diagnosed: 10, failed: 0 })
    return [] if read_baseline(path)['converted'] == 100

    return ['baseline round trip']
  end
end)

options = { fetch: false, check: false, write: false, json: false }
ARGV.each do |arg|
  case arg
  when '--fetch' then options[:fetch] = true
  when '--check' then options[:check] = true
  when '--write-baseline' then options[:write] = true
  when '--self-test'
    self_test
    exit 0
  when '--json' then options[:json] = true
  when '-h', '--help'
    puts 'Usage: check_rbs_corpus.rb [--fetch] [--check | --write-baseline] [--json] [--self-test]'
    exit 0
  else
    warn "rbs_corpus: unknown option #{arg}"
    exit 2
  end
end

unless File.file?(TARTAN_BIN) && File.executable?(TARTAN_BIN)
  warn "rbs_corpus: tartan binary not found at #{TARTAN_BIN}; build with ./scripts/with_prism.sh shards build"
  exit 2
end

counters, failures = convert_corpus(TARTAN_BIN, options[:fetch])
if options[:json]
  details = {
    gems: counters[:gems],
    files: counters[:files],
    converted: counters[:converted],
    diagnosed: counters[:diagnosed],
    failed: counters[:failed],
    failures: failures
  }
  puts JSON.generate(details)
else
  puts "rbs_corpus: gems=#{counters[:gems]} files=#{counters[:files]} " \
       "converted=#{counters[:converted]} diagnosed=#{counters[:diagnosed]} failed=#{counters[:failed]}"
end

failures.each { |line| warn "rbs_corpus: failed #{line}" } unless failures.empty?

if options[:write]
  write_baseline(BASELINE, counters)
  puts "wrote #{BASELINE}"
  exit 0
end

if options[:check]
  unless File.file?(BASELINE)
    warn "rbs_corpus: baseline missing at #{BASELINE}"
    exit 2
  end
  problems = regressions(read_baseline(BASELINE), counters)
  unless problems.empty?
    problems.each { |line| warn "rbs_corpus: #{line}" }
    exit 1
  end
  puts 'rbs_corpus: counters match the pinned baseline'
end
