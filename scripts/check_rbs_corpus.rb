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
GEM_CACHE = ENV['TARTAN_GEM_CACHE'] || File.join(ENV['HOME'] || Dir.tmpdir, '.cache', 'tartan', 'gems')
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

def sha256_of(path)
  Digest::SHA256.file(path).hexdigest
end

def download(url, destination, redirects = 3)
  raise "too many redirects fetching #{url}" if redirects < 0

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

def archive_path(gem)
  File.join(GEM_CACHE, "#{gem[:name]}-#{gem[:version]}.gem")
end

def unpacked_dir(gem)
  File.join(GEM_CACHE, "#{gem[:name]}-#{gem[:version]}")
end

def ensure_gem(gem, fetch)
  dir = unpacked_dir(gem)
  archive = archive_path(gem)
  if File.directory?(dir)
    if File.file?(archive)
      actual = sha256_of(archive)
      unless actual == gem[:sha256]
        abort "rbs_corpus: #{gem[:name]}-#{gem[:version]}.gem has sha256 #{actual}, expected #{gem[:sha256]}"
      end
    end
    return
  end

  unless fetch
    abort "rbs_corpus: no unpacked #{gem[:name]}-#{gem[:version]} at #{dir}; pass --fetch to download pinned gems"
  end

  FileUtils.mkdir_p(GEM_CACHE)
  unless File.file?(archive)
    url = "https://rubygems.org/gems/#{gem[:name]}-#{gem[:version]}.gem"
    download(url, archive)
  end
  actual = sha256_of(archive)
  unless actual == gem[:sha256]
    abort "rbs_corpus: #{gem[:name]}-#{gem[:version]}.gem has sha256 #{actual}, expected #{gem[:sha256]}"
  end
  Gem::Package.new(archive).extract_files(dir)
end

def run_tartan(bin, source, output)
  _stdout, stderr, status = Open3.capture3(bin, 'declarations', '-o', output, source)
  [status.exitstatus, stderr]
end

def convert_corpus(bin, fetch)
  counters = { gems: 0, files: 0, converted: 0, diagnosed: 0, failed: 0 }
  failures = []
  CORPUS.each do |gem|
    ensure_gem(gem, fetch)
    counters[:gems] += 1
    gem[:files].each do |relative|
      source = File.join(unpacked_dir(gem), relative)
      unless File.file?(source)
        abort "rbs_corpus: missing #{source} in the unpacked gem"
      end
      counters[:files] += 1
      Dir.mktmpdir('rbs-corpus') do |tmp|
        output = File.join(tmp, 'declarations.json')
        status, stderr = run_tartan(bin, source, output)
        diagnostics = stderr.lines.map(&:strip).reject(&:empty?)
        if status == 2 || !File.file?(output)
          counters[:failed] += 1
          failures << "#{gem[:name]}-#{gem[:version]}/#{relative}: #{diagnostics.join('; ')}"
          next
        end
        document = JSON.parse(File.read(output))
        unless document['schema_version'] == 1 && document['methods'].is_a?(Array)
          counters[:failed] += 1
          failures << "#{gem[:name]}-#{gem[:version]}/#{relative}: document is not schema_version 1"
          next
        end
        probe = File.join(tmp, 'probe.rb')
        File.write(probe, "class AcceptanceProbe\nend\n")
        _out, ir_err, ir_status = Open3.capture3(bin, 'ir', probe, '--declarations', output, '--format', 'json')
        unless ir_status.exitstatus.zero?
          counters[:failed] += 1
          failures << "#{gem[:name]}-#{gem[:version]}/#{relative}: tartan ir rejected the document (#{ir_err.strip})"
          next
        end
        counters[:converted] += document['methods'].size
        counters[:diagnosed] += diagnostics.size if status == 1
      end
    end
  end
  [counters, failures]
end

def read_baseline(path)
  rows = {}
  File.readlines(path).each do |line|
    stripped = line.strip
    next if stripped.empty? || stripped.start_with?('#')

    key, value = stripped.split("\t", 2)
    rows[key] = value.to_i if key && value
  end
  rows
end

def write_baseline(path, counters)
  lines = [
    '# RBS/RBI corpus agreement baseline: pinned gem signatures converted by scripts/check_rbs_corpus.rb.',
    '# The gems are fetched into ~/.cache/tartan/gems and never committed.',
    '# converted may not fall; diagnosed, failed and files may not rise or change.'
  ]
  %w[gems files converted diagnosed failed].each do |key|
    lines << "#{key}\t#{counters[key.to_sym]}"
  end
  File.write(path, lines.join("\n") + "\n")
end

def regressions(baseline, counters)
  problems = []
  if baseline.key?('files') && baseline['files'] != counters[:files]
    problems << "files changed from #{baseline['files']} to #{counters[:files]}"
  end
  if baseline.key?('converted') && counters[:converted] < baseline['converted']
    problems << "converted fell from #{baseline['converted']} to #{counters[:converted]}"
  end
  if baseline.key?('diagnosed') && counters[:diagnosed] > baseline['diagnosed']
    problems << "diagnosed rose from #{baseline['diagnosed']} to #{counters[:diagnosed]}"
  end
  if baseline.key?('failed') && counters[:failed] > baseline['failed']
    problems << "failed rose from #{baseline['failed']} to #{counters[:failed]}"
  end
  problems
end

def self_test
  baseline = { 'gems' => 5, 'files' => 9, 'converted' => 100, 'diagnosed' => 10, 'failed' => 0 }
  dropped = regressions(baseline, { gems: 5, files: 9, converted: 99, diagnosed: 10, failed: 0 })
  raised = regressions(baseline, { gems: 5, files: 9, converted: 100, diagnosed: 11, failed: 0 })
  broken = regressions(baseline, { gems: 5, files: 9, converted: 100, diagnosed: 10, failed: 1 })
  problems = []
  problems << 'converted drop' unless dropped.any? { |line| line.include?('converted fell') }
  problems << 'diagnosed rise' unless raised.any? { |line| line.include?('diagnosed rose') }
  problems << 'failure rise' unless broken.any? { |line| line.include?('failed rose') }
  Dir.mktmpdir('rbs-corpus-self-test') do |dir|
    path = File.join(dir, 'baseline.txt')
    write_baseline(path, { gems: 5, files: 9, converted: 100, diagnosed: 10, failed: 0 })
    problems << 'baseline round trip' unless read_baseline(path)['converted'] == 100
  end
  unless problems.empty?
    warn "rbs_corpus self-test failed: #{problems.join(', ')}"
    exit 1
  end
  puts 'rbs_corpus self-test: converted drop, diagnosed rise and failure rise caught'
end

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

if !failures.empty?
  failures.each { |line| warn "rbs_corpus: failed #{line}" }
end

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
