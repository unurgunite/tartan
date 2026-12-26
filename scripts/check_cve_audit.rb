#!/usr/bin/env ruby
# frozen_string_literal: true

# Runs `tartan c-audit` over old gem releases that carry published CVEs and
# compares each one with the release that fixed the CVE.  A CVE counts as
# detected when a finding at a fix site is present in the vulnerable release
# and gone from the fixed one; a finding that exists in both releases is an
# unrelated guard report, not a detection.  The pinned releases are fetched
# into a cache outside the repository, and the baseline keeps the counters and
# detection flags so a later c-audit model that starts catching a known bug
# shows up as a drift.
#
#   ruby scripts/check_cve_audit.rb --fetch --check
#   ruby scripts/check_cve_audit.rb --save
#   ruby scripts/check_cve_audit.rb --self-test

require 'fileutils'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
BASELINE = File.join(__dir__, 'cve_audit.json')
SCHEMA_VERSION = 1
TARTAN_BIN = ENV['TARTAN_BIN'] || File.join(ROOT, 'bin', 'tartan')
CACHE = ENV['TARTAN_CVE_GEMS'] || File.join(Dir.home, '.cache', 'tartan', 'cve-gems')

# Each target is a gem release with a published CVE.  A CVE lists the source
# sites (file, function) its fix touched; c-audit detects the CVE when one of
# its findings sits on one of those sites.
TARGETS = {
  'oj-3.16.9' => {
    'gem' => 'oj',
    'version' => '3.16.9',
    'patched_version' => '3.17.3',
    'sources' => ['ext/oj/*.c'],
    'cves' => [
      { 'cve' => 'CVE-2026-54500', 'class' => 'uninitialized stack read',
        'sites' => [%w[intern.c form_attr], %w[usual.c form_attr]] },
      { 'cve' => 'CVE-2026-54900', 'class' => 'negative-size memcpy',
        'sites' => [%w[usual.c form_attr], %w[usual.c push_key]] },
      { 'cve' => 'CVE-2026-54592', 'class' => 'stack buffer overflow',
        'sites' => [%w[fast.c doc_each_child]] },
      { 'cve' => 'CVE-2026-54896', 'class' => 'heap buffer overflow',
        'sites' => [%w[dump_object.c dump_obj_attrs], %w[dump_object.c dump_circular_obj]] },
      { 'cve' => 'CVE-2026-54502', 'class' => 'stack buffer overflow',
        'sites' => [%w[dump_object.c dump_obj_attrs], %w[dump_object.c dump_circular_obj]] },
      { 'cve' => 'CVE-2026-54903', 'class' => 'integer overflow',
        'sites' => [%w[parse.c read_str]] },
      { 'cve' => 'CVE-2026-54898', 'class' => 'use-after-free',
        'sites' => [%w[parser.c parse]] },
      { 'cve' => 'CVE-2026-54899', 'class' => 'use-after-free',
        'sites' => [%w[usual.c mark], %w[usual.c dfree]] },
      { 'cve' => 'CVE-2026-54901', 'class' => 'use-after-free',
        'sites' => [%w[parser.c parser_mark]] },
      { 'cve' => 'CVE-2026-54902', 'class' => 'use-after-free',
        'sites' => [%w[saj.c saj_parse], %w[saj.c call_add_value]] },
      { 'cve' => 'CVE-2026-54897', 'class' => 'use-after-free',
        'sites' => [%w[fast.c doc_each_child], %w[fast.c doc_each_leaf]] }
    ]
  },
  'json-2.19.8' => {
    'gem' => 'json',
    'version' => '2.19.8',
    'patched_version' => '2.19.9',
    'sources' => ['ext/json/ext/parser/parser.c', 'ext/json/ext/generator/generator.c'],
    'cves' => [
      { 'cve' => 'CVE-2026-54696', 'class' => 'heap buffer overflow',
        'sites' => [%w[fbuffer.h fbuffer_do_inc_capa], %w[fbuffer.h fbuffer_realloc]] }
    ]
  },
  'json-2.19.2' => {
    'gem' => 'json',
    'version' => '2.19.2',
    'patched_version' => '2.19.3',
    'sources' => ['ext/json/ext/parser/parser.c', 'ext/json/ext/generator/generator.c'],
    'cves' => [
      { 'cve' => 'CVE-2026-141523', 'class' => 'out-of-bounds write',
        'sites' => [%w[parser.c json_string_unescape]] }
    ]
  },
  'msgpack-1.8.0' => {
    'gem' => 'msgpack',
    'version' => '1.8.0',
    'patched_version' => '1.8.2',
    'sources' => ['ext/msgpack/*.c'],
    'cves' => [
      { 'cve' => 'CVE-2026-54522', 'class' => 'use-after-free',
        'sites' => [%w[buffer.c msgpack_buffer_clear], %w[buffer.c _msgpack_buffer_shift_chunk]] }
    ]
  },
  'zlib-3.2.2' => {
    'gem' => 'zlib',
    'version' => '3.2.2',
    'patched_version' => '3.2.3',
    'sources' => ['ext/zlib/zlib.c'],
    'cves' => [
      { 'cve' => 'CVE-2026-27820', 'class' => 'buffer overflow',
        'sites' => [%w[zlib.c zstream_buffer_ungets]] }
    ]
  },
  'ox-2.8.1' => {
    'gem' => 'ox',
    'version' => '2.8.1',
    'patched_version' => '2.8.2',
    'sources' => ['ext/ox/*.c'],
    'cves' => [
      { 'cve' => 'CVE-2017-16229', 'class' => 'stack buffer over-read',
        'sites' => [%w[sax_buf.c read_from_str]] }
    ]
  },
  'redcarpet-3.3.1' => {
    'gem' => 'redcarpet',
    'version' => '3.3.1',
    'patched_version' => '3.3.2',
    'sources' => ['ext/redcarpet/*.c'],
    'cves' => [
      { 'cve' => 'CVE-2015-5147', 'class' => 'stack overflow',
        'sites' => [%w[html.c header_anchor]] }
    ]
  },
  'yajl-ruby-1.4.1' => {
    'gem' => 'yajl-ruby',
    'version' => '1.4.1',
    'patched_version' => '1.4.2',
    'sources' => ['ext/yajl/*.c'],
    'cves' => [
      { 'cve' => 'CVE-2022-24795', 'class' => 'integer overflow',
        'sites' => [%w[yajl_buf.c yajl_buf_ensure_available]] }
    ]
  },
  'cgi-0.3.0' => {
    'gem' => 'cgi',
    'version' => '0.3.0',
    'patched_version' => '0.3.1',
    'sources' => ['ext/cgi/escape/escape.c'],
    'cves' => [
      { 'cve' => 'CVE-2021-41816', 'class' => 'buffer overrun',
        'sites' => [%w[escape.c optimized_escape_html]] }
    ]
  },
  'graphql-c_parser-1.1.3' => {
    'gem' => 'graphql-c_parser',
    'version' => '1.1.3',
    'patched_version' => '1.1.4',
    'sources' => ['ext/graphql_c_parser_ext/*.c'],
    'cves' => [
      { 'cve' => 'GHSA-52mm-32rv-3rpg', 'class' => 'use-after-free',
        'sites' => [%w[graphql_c_parser_ext.c GraphQL_CParser_Parser_c_parse], %w[lexer.c tokenize]] }
    ]
  },
  'ccsv-1.1.0' => {
    'gem' => 'ccsv',
    'version' => '1.1.0',
    'sources' => ['ext/ccsv.c'],
    'cves' => [
      { 'cve' => 'CVE-2017-15364', 'class' => 'double free',
        'sites' => [%w[ccsv.c foreach]] }
    ]
  }
}.freeze

def build_document(fetch)
  TARGETS.to_h do |name, spec|
    gem = spec.fetch('gem')
    version = spec.fetch('version')
    patched_version = spec['patched_version']
    vulnerable = run_audit(name, gem, version, spec, fetch)
    patched = patched_version ? run_audit(name, gem, patched_version, spec, fetch) : nil
    findings = vulnerable['findings'] || []
    cves = detected_cves(vulnerable, patched, spec.fetch('cves'))
    [name, {
      'gem' => gem,
      'version' => version,
      'patched_version' => patched_version,
      'functions' => (vulnerable['functions'] || []).size,
      'findings' => findings.size,
      'cutoffs' => (vulnerable['cutoffs'] || []).size,
      'patched_findings' => patched ? (patched['findings'] || []).size : nil,
      'fixed_findings' => patched ? finding_keys(vulnerable).count { |key| !finding_keys(patched).include?(key) } : nil,
      'detected' => cves.count { |cve| cve['detected'] },
      'cve_total' => cves.size,
      'cves' => cves
    }]
  end
end

def run_audit(name, gem, version, spec, fetch)
  dir = gem_dir(gem, version, fetch)
  args = [TARTAN_BIN, 'c-audit', '--format', 'json']
  include_dirs(dir).each { |path| args += ['--include', path] }
  args += source_files(dir, spec.fetch('sources'))
  stdout, stderr, status = Open3.capture3(*args, chdir: ROOT)
  unless status.exitstatus <= 1 && !stdout.strip.empty?
    die "#{name}: c-audit failed with #{status.exitstatus}: #{stderr.strip}"
  end

  JSON.parse(stdout)
rescue JSON::ParserError => error
  die "#{name}: c-audit produced invalid JSON: #{error.message}"
end

def gem_dir(gem, version, fetch)
  dir = File.join(CACHE, "#{gem}-#{version}")
  return dir if Dir.exist?(dir)

  die "#{gem} #{version} is not unpacked in #{CACHE}; pass --fetch to download it" unless fetch

  FileUtils.mkdir_p(CACHE)
  archive = "#{gem}-#{version}.gem"
  Dir.chdir(CACHE) do
    _, error, status = Open3.capture3('gem', 'fetch', gem, '-v', version)
    die "cannot fetch #{gem} #{version}: #{error.strip}" unless status.success?
    _, error, status = Open3.capture3('gem', 'unpack', archive)
    die "cannot unpack #{archive}: #{error.strip}" unless status.success?
  end
  dir
end

def source_files(dir, patterns)
  files = patterns.flat_map { |pattern| Dir.glob(File.join(dir, pattern)) }.uniq.sort
  die "no C sources found under #{dir} for #{patterns.join(', ')}" if files.empty?

  files
end

def include_dirs(dir)
  dirs = [RbConfig::CONFIG['rubyhdrdir'], RbConfig::CONFIG['rubyarchhdrdir']].compact
  dirs + Dir.glob(File.join(dir, 'ext', '**', '')).select { |path| File.directory?(path) }
end

def report(document, problems)
  lines = document.map do |name, entry|
    format('%-22s %6d functions %4d findings %4d cutoffs  %d/%d CVEs flagged',
           name, entry['functions'], entry['findings'], entry['cutoffs'], entry['detected'],
           entry['cve_total'])
  end
  lines.concat(problems.map { |problem| "problem: #{problem}" })
  lines.join("\n")
end

def self_test
  cves = [
    { 'cve' => 'CVE-1', 'class' => 'overflow', 'sites' => [%w[a.c target]] },
    { 'cve' => 'CVE-2', 'class' => 'use-after-free', 'sites' => [%w[b.c other]] }
  ]
  vulnerable = { 'findings' => [
    { 'file' => '/x/a.c', 'function' => 'target', 'operation' => 'RSTRING_LEN' },
    { 'file' => '/x/b.c', 'function' => 'other', 'operation' => 'RSTRING_PTR' }
  ] }
  shared = { 'findings' => [
    { 'file' => '/x/a.c', 'function' => 'target', 'operation' => 'RSTRING_LEN' },
    { 'file' => '/x/b.c', 'function' => 'other', 'operation' => 'RSTRING_PTR' }
  ] }
  results = detected_cves(vulnerable, shared, cves)
  checks = []
  checks << 'shared finding is not a detection' if results[0]['detected'] || results[1]['detected']
  fixed = { 'findings' => [{ 'file' => '/x/a.c', 'function' => 'target', 'operation' => 'RSTRING_LEN' }] }
  results = detected_cves(vulnerable, fixed, cves)
  checks << 'fixed finding is a detection' unless results[1]['detected'] && results[1]['site'] == 'b.c:other'
  checks << 'unpatched finding counts' unless detected_cves(vulnerable, nil, cves)[1]['detected']
  baseline = { 't' => { 'functions' => 10, 'findings' => 2, 'cutoffs' => 1, 'patched_findings' => 2,
                        'fixed_findings' => 0, 'detected' => 0, 'cve_total' => 2, 'cves' => results } }
  checks << 'identical baseline' unless compare(baseline, baseline).empty?
  moved = { 't' => baseline['t'].merge('detected' => 1) }
  checks << 'detection change' unless compare(baseline, moved).any? { |line| line.include?('detected CVEs changed') }
  shifted = { 't' => baseline['t'].merge('findings' => 3) }
  checks << 'finding drift' unless compare(baseline, shifted).any? { |line| line.include?('findings changed') }
  missing = {}
  checks << 'missing target' unless compare(baseline, missing).any? { |line| line.include?('missing from the audit') }
  Dir.mktmpdir('cve-audit-self-test') do |dir|
    path = File.join(dir, 'baseline.json')
    File.write(path, "#{JSON.pretty_generate('schema_version' => SCHEMA_VERSION, 'targets' => baseline)}\n")
    checks << 'baseline round trip' unless read_baseline(path)['targets'] == baseline
  end
  unless checks.empty?
    warn "cve_audit self-test failed: #{checks.join(', ')}"
    exit 1
  end
  puts 'cve_audit self-test: CVE site matching and baseline drift caught'
end

def detected_cves(vulnerable, patched, cves)
  vulnerable_keys = finding_keys(vulnerable)
  fixed_keys = patched ? finding_keys(patched) : []
  cves.map do |cve|
    hit = cve.fetch('sites').find do |file, function|
      vulnerable_keys.any? { |key| key[0] == file && key[1] == function && !fixed_keys.include?(key) }
    end
    { 'cve' => cve.fetch('cve'), 'class' => cve.fetch('class'), 'detected' => !hit.nil?,
      'site' => hit&.join(':') }
  end
end

def finding_keys(audit)
  (audit['findings'] || []).map do |finding|
    [File.basename(finding['file'].to_s), finding['function'].to_s, finding['operation'].to_s]
  end
end

def compare(baseline, actual)
  problems = []
  baseline.each do |name, expected|
    found = actual[name]
    unless found
      problems << "#{name}: target is missing from the audit"
      next
    end
    %w[functions findings cutoffs patched_findings fixed_findings].each do |key|
      next if expected[key].nil? && found[key].nil?

      problems << "#{name} #{key} changed from #{expected[key]} to #{found[key]}" if expected[key] != found[key]
    end
    problems << "#{name} detected CVEs changed from #{expected['detected']} to #{found['detected']}" if
      expected['detected'] != found['detected']
    expected.fetch('cves', []).each do |cve|
      current = found.fetch('cves', []).find { |entry| entry['cve'] == cve['cve'] }
      next if current && current['detected'] == cve['detected']

      problems << "#{name} #{cve['cve']} detection changed from #{cve['detected']} to #{current&.fetch('detected')}"
    end
  end
  problems
end

def read_baseline(path)
  JSON.parse(File.read(path))
rescue JSON::ParserError => error
  die "cannot parse baseline #{path}: #{error.message}"
end

def die(message)
  warn "cve_audit: #{message}"
  exit 2
end

if ARGV.include?('--self-test')
  self_test
  exit 0
end

fetch = ARGV.include?('--fetch')
json = ARGV.include?('--json')
save = ARGV.include?('--save') || ARGV.include?('--write-baseline')
check = ARGV.include?('--check')
ARGV.each do |arg|
  die "unknown option #{arg}" unless %w[--fetch --json --save --write-baseline --check --self-test -h
                                        --help].include?(arg)
end

if ARGV.include?('-h') || ARGV.include?('--help')
  puts 'usage: ruby scripts/check_cve_audit.rb [--fetch] [--check] [--save] [--json] [--self-test]'
  exit 0
end

document = build_document(fetch)
if save
  File.write(BASELINE, "#{JSON.pretty_generate('schema_version' => SCHEMA_VERSION, 'targets' => document)}\n")
  puts "cve_audit: wrote #{BASELINE.delete_prefix("#{ROOT}/")} for #{document.size} targets"
elsif check
  baseline = read_baseline(BASELINE).fetch('targets')
  problems = compare(baseline, document)
  if json
    puts JSON.pretty_generate('schema_version' => SCHEMA_VERSION, 'targets' => document, 'problems' => problems)
  else
    puts report(document, problems)
    puts problems.empty? ? 'cve_audit: counters match the pinned baseline' : "cve_audit: #{problems.size} problems"
  end
  exit 1 unless problems.empty?
elsif json
  puts JSON.pretty_generate('schema_version' => SCHEMA_VERSION, 'targets' => document)
else
  puts report(document, [])
end
