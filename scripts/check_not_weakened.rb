#!/usr/bin/env ruby
# frozen_string_literal: true

# Refuse a pull request that weakens the checks.
#
# The workflow runs this script from the base branch. It never executes code
# from the pull request: the merge is computed as data with git merge-tree and
# both trees are read through git archive.

require 'fileutils'
require 'find'
require 'json'
require 'open3'
require 'rubygems/package'
require 'tempfile'
require 'tmpdir'

ROOT = File.expand_path(ENV['TARTAN_REPO_ROOT'] || File.expand_path('..', __dir__))
AUDIT_FILE = 'scripts/audited_theorems.txt'
COVERAGE_FILE = '.tartan/coverage-baseline.json'
BENCH_FILE = 'scripts/benchmarks.txt'
PREMISE_FILE = 'scripts/premise_digests.json'
CI_FILE = '.github/workflows/ci.yml'
HELD_FILE = 'scripts/held_verdicts.txt'
HOLES_FILE = 'scripts/known_holes.txt'
SUPPRESSION_PATTERNS = [
  '# ameba:disable',
  '# rubocop:disable',
  '# catalyst:disable',
  '// NOLINT',
  '# noqa',
  '# type: ignore'
].freeze
REQUIRED_PREFIXES = ['corpus/', 'spec/fixtures/', 'docs/adr/'].freeze
REQUIRED_ROOT_DOCS = [
  'README.md',
  'CHANGELOG.md',
  'THREAT-MODEL.md',
  'CONTRACTS.md',
  'COVERAGE.md',
  'DIAGNOSTICS.md',
  'SEMANTICS.md',
  'SERVER.md',
  'MUTATIONS.md',
  'FIDELITY.md',
  'RUNTIME.md',
  'ZJIT.md',
  'YJIT.md',
  'CRUBY-CORPUS.md',
  'TOOLCHAIN.md',
  'TRUST.md',
  'EXPERIMENTS.md',
  'RBS-DRIFT.md',
  'YARV.md',
  'CRUBY-DRIFT.md'
].freeze

class CheckFailed < StandardError; end

def main
  base = nil
  head = nil
  quick = false
  index = 0
  while index < ARGV.length
    arg = ARGV[index]
    case arg
    when '--base'
      base = ARGV[index + 1]
      index += 2
    when '--head'
      head = ARGV[index + 1]
      index += 2
    when '--self-test'
      quick = true
      index += 1
    when '-h', '--help'
      puts 'usage: check_not_weakened.rb --base REV --head REV | --self-test'
      return 0
    else
      warn "not-weakened: unknown option #{arg}"
      return 2
    end
  end
  return self_test if quick

  if base.nil? || head.nil?
    warn 'not-weakened: --base and --head are required'
    return 2
  end

  begin
    base_sha = resolve_revision(base)
    head_sha = resolve_revision(head)
    tree = merged_tree(base_sha, head_sha)
    failures = []
    Dir.mktmpdir('tartan-not-weakened-') do |work|
      base_dir = File.join(work, 'base')
      merged_dir = File.join(work, 'merged')
      FileUtils.mkdir_p([base_dir, merged_dir])
      extract(base_sha, base_dir)
      extract(tree, merged_dir)
      compare(base_dir, merged_dir, failures)
    end
  rescue CheckFailed => error
    warn "not-weakened: #{error.message}"
    return 1
  end

  unless failures.empty?
    failures.each { |failure| warn "not-weakened: #{failure}" }
    return 1
  end
  puts 'not-weakened: no recorded result, check or theorem was weakened'
  0
end

def self_test
  failures = []
  Dir.mktmpdir('tartan-guard-self-test') do |work|
    base = File.join(work, 'base')
    merged = File.join(work, 'merged')
    FileUtils.mkdir_p([base, merged])
    write_fixture(base)
    write_fixture(merged)

    check = lambda do |label, overrides, expected|
      target = File.join(work, label)
      FileUtils.mkdir_p(target)
      write_fixture(target, overrides)
      problems = []
      begin
        compare(base, target, problems)
      rescue CheckFailed => error
        problems << error.message
      end
      if expected.nil?
        failures << "#{label}: expected clean, got #{problems.join('; ')}" unless problems.empty?
      elsif problems.none? { |problem| problem.include?(expected) }
        failures << "#{label}: expected #{expected.inspect}, got #{problems.join('; ')}"
      end
    end

    check.call('clean', {}, nil)
    check.call('specs', { 'spec/sample_spec.cr' => "it \"works\" do\nend\n" },
               'fewer Crystal examples')
    check.call('axiom', { 'lean/Extra.lean' => "sorry\n" }, 'new sorry, admit or custom axiom')
    check.call('suppression', { 'lib/a.rb' => "#{SUPPRESSION_PATTERNS.first}\n" }, 'new lint suppression')
    check.call('coverage',
               { '.tartan/coverage-baseline.json' => '{"summary":{"proven":9,"effective_proven_ratio":0.5}}' },
               'coverage baseline proved fell')
    check.call('premises', { 'scripts/premise_digests.json' => '{"verified":0,"entries":[]}' },
               'premise digest ledger verified count fell')
    check.call('benchmark', { 'scripts/benchmarks.txt' => "lean_cold_ms\t200\n" }, 'benchmark budget raised')
    check.call('job', { '.github/workflows/ci.yml' => "jobs:\n  other:\n    runs-on: ubuntu-latest\n" },
               'CI jobs removed')
    check.call('theorem', { 'scripts/audited_theorems.txt' => "audited_ok\n" },
               'audited theorem list shrank')
    check.call('held', { 'scripts/held_verdicts.txt' => "lib/a.rb\tA#y\tproven\n" }, 'held verdict removed')
    check.call('holes', { 'scripts/known_holes.txt' => "holes\t1\nlib/b.rb\tB#z\tcutoff\n" },
               'known holes grew')
    check.call('docs', { 'README.md' => nil }, 'removed guarded files')
  end

  if failures.empty?
    puts 'not-weakened self-test: clean and refusal cases passed'
    return 0
  end

  failures.each { |failure| warn "not-weakened self-test: #{failure}" }
  1
end

def resolve_revision(rev)
  stdout, _stderr, status = Open3.capture3('git', 'rev-parse', '--verify', "#{rev}^{commit}", chdir: ROOT.to_s)
  raise CheckFailed, "unknown revision: #{rev}" unless status.success?

  stdout.strip
end

def merged_tree(base, head)
  stdout, _, status = Open3.capture3('git', 'merge-tree', '--write-tree', base, head, chdir: ROOT.to_s)
  raise CheckFailed, 'the pull request does not merge cleanly; resolve the conflict first' unless status.success?

  stdout.lines.first.to_s.strip
end

def extract(tree, destination)
  Tempfile.create(['tartan-guard', '.tar']) do |handle|
    handle.binmode
    pid = Process.spawn('git', 'archive', '--format=tar', tree, chdir: ROOT.to_s, out: handle)
    _pid, status = Process.wait2(pid)
    raise CheckFailed, "git archive #{tree} failed: exit #{status.exitstatus}" unless status.success?

    handle.rewind
    Gem::Package::TarReader.new(handle) do |tar|
      tar.each do |entry|
        target = File.expand_path(entry.full_name, destination.to_s)
        prefix = File.expand_path(destination.to_s) + File::SEPARATOR
        next unless target.start_with?(prefix)
        next if entry.directory? && target == destination.to_s

        if entry.directory?
          FileUtils.mkdir_p(target)
        elsif entry.file?
          FileUtils.mkdir_p(File.dirname(target))
          File.binwrite(target, entry.read.to_s)
        end
      end
    end
  end
end

def compare(base, merged, failures)
  base_specs = count_pattern(base, '^\\s*(?:it|example)\\s+[\'\"]', ['.cr'])
  merged_specs = count_pattern(merged, '^\\s*(?:it|example)\\s+[\'\"]', ['.cr'])
  failures << "fewer Crystal examples: #{base_specs} -> #{merged_specs}" if merged_specs < base_specs

  base_lean_tests = count_pattern(base, '^\\s*theorem\\s+', ['.lean'])
  merged_lean_tests = count_pattern(merged, '^\\s*theorem\\s+', ['.lean'])
  failures << "fewer Lean theorems: #{base_lean_tests} -> #{merged_lean_tests}" if merged_lean_tests < base_lean_tests

  base_axioms = lean_axioms(base)
  merged_axioms = lean_axioms(merged)
  failures << "new sorry, admit or custom axiom: #{base_axioms} -> #{merged_axioms}" if merged_axioms > base_axioms

  suppression = SUPPRESSION_PATTERNS.map { |item| Regexp.escape(item) }.join('|')
  suffixes = ['.cr', '.rb', '.py', '.sh', '.yml', '.yaml']
  base_suppressions = count_pattern(base, suppression, suffixes)
  merged_suppressions = count_pattern(merged, suppression, suffixes)
  if merged_suppressions > base_suppressions
    failures << "new lint suppression: #{base_suppressions} -> #{merged_suppressions}"
  end

  base_coverage = coverage_summary(base)
  merged_coverage = coverage_summary(merged)
  if merged_coverage.fetch('proven', 0) < base_coverage.fetch('proven', 0)
    failures << "coverage baseline proved fell: #{base_coverage['proven']} -> #{merged_coverage['proven']}"
  end
  if merged_coverage.fetch('effective_proven_ratio', 0) < base_coverage.fetch('effective_proven_ratio', 0)
    failures << 'coverage baseline effective ratio fell: ' \
                "#{base_coverage['effective_proven_ratio']} -> #{merged_coverage['effective_proven_ratio']}"
  end

  base_premises = premise_verified(base)
  merged_premises = premise_verified(merged)
  if merged_premises < base_premises
    failures << "premise digest ledger verified count fell: #{base_premises} -> #{merged_premises}"
  end

  base_budgets = benchmark_budgets(base)
  merged_budgets = benchmark_budgets(merged)
  base_budgets.each do |name, value|
    if !merged_budgets.key?(name)
      failures << "benchmark budget removed: #{name}"
    elsif merged_budgets[name] > value
      failures << "benchmark budget raised: #{name} #{value} -> #{merged_budgets[name]}"
    end
  end

  base_jobs = ci_jobs(base)
  merged_jobs = ci_jobs(merged)
  lost_jobs = (base_jobs - merged_jobs).sort
  failures << "CI jobs removed: #{lost_jobs.join(', ')}" unless lost_jobs.empty?

  base_theorems = audited_theorems(base)
  merged_theorems = audited_theorems(merged)
  lost_theorems = (base_theorems - merged_theorems).sort
  failures << "audited theorem list shrank: #{lost_theorems.join(', ')}" unless lost_theorems.empty?

  base_held = read_text(base, HELD_FILE).nil? ? {} : registry_rows(base, HELD_FILE)
  merged_held = registry_rows(merged, HELD_FILE)
  base_held.each do |key, verdict|
    if !merged_held.key?(key)
      failures << "held verdict removed: #{key[0]} #{key[1]}"
    elsif merged_held[key] != verdict
      failures << "held verdict weakened: #{key[0]} #{key[1]} #{verdict} -> #{merged_held[key]}"
    end
  end

  base_holes = read_text(base, HOLES_FILE).nil? ? {} : known_holes(base)
  merged_holes = known_holes(merged)
  added_holes = (merged_holes.keys - base_holes.keys).sort
  unless added_holes.empty?
    failures << "known holes grew: #{added_holes.map { |path, symbol| "#{path} #{symbol}" }.join(', ')}"
  end

  required_files(base, merged, failures)
end

def count_pattern(root, pattern, suffixes)
  expression = Regexp.new(pattern, Regexp::MULTILINE)
  walk_files(root).sum do |relative|
    next 0 unless suffixes.include?(File.extname(relative))

    text = read_text(root, relative) || ''
    text.scan(expression).length
  end
end

def lean_axioms(root)
  total = 0
  walk_files(root).each do |relative|
    next unless File.extname(relative) == '.lean'
    next unless relative.split('/').first == 'lean'

    text = strip_lean_comments(read_text(root, relative) || '')
    total += text.scan(/^\s*(?:axiom|constant)\b/).length
    total += text.scan(/\b(?:sorry|admit)\b/).length
  end
  total
end

def strip_lean_comments(text)
  kept = +''
  depth = 0
  index = 0
  while index < text.length
    if text[index, 2] == '/-'
      depth += 1
      index += 2
    elsif depth.positive? && text[index, 2] == '-/'
      depth -= 1
      index += 2
    elsif depth.zero? && text[index, 2] == '--'
      newline = text.index("\n", index)
      index = newline.nil? ? text.length : newline
    elsif depth.positive?
      index += 1
    else
      kept << text[index]
      index += 1
    end
  end
  kept
end

def known_holes(root)
  text = read_text(root, HOLES_FILE)
  raise CheckFailed, "#{HOLES_FILE} is missing" if text.nil?

  rows = registry_rows(root, HOLES_FILE)
  count = nil
  text.each_line do |raw|
    line = raw.chomp
    next unless line.start_with?("holes\t")

    begin
      count = Integer(line.split("\t", 2)[1], 10)
    rescue ArgumentError
      raise CheckFailed, "#{HOLES_FILE} has a malformed holes header"
    end
  end
  raise CheckFailed, "#{HOLES_FILE} has no holes header" if count.nil?
  raise CheckFailed, "#{HOLES_FILE} says #{count} holes but lists #{rows.length}" if count != rows.length

  rows
end

def registry_rows(root, relative)
  text = read_text(root, relative)
  raise CheckFailed, "#{relative} is missing" if text.nil?

  rows = {}
  text.each_line do |raw|
    line = raw.chomp
    next if line.empty? || line.start_with?('#')

    cells = line.split("\t", -1)
    rows[[cells[0], cells[1]]] = cells[2] if cells.length >= 3
  end
  rows
end

def coverage_summary(root)
  text = read_text(root, COVERAGE_FILE)
  raise CheckFailed, "#{COVERAGE_FILE} is missing" if text.nil?

  begin
    document = JSON.parse(text)
  rescue JSON::ParserError => error
    raise CheckFailed, "#{COVERAGE_FILE} is not valid JSON: #{error.message}"
  end
  summary = document['summary']
  raise CheckFailed, "#{COVERAGE_FILE} has no summary" unless summary.is_a?(Hash)

  summary
end

def premise_verified(root)
  text = read_text(root, PREMISE_FILE)
  raise CheckFailed, "#{PREMISE_FILE} is missing" if text.nil?

  begin
    document = JSON.parse(text)
  rescue JSON::ParserError => error
    raise CheckFailed, "#{PREMISE_FILE} is not valid JSON: #{error.message}"
  end
  verified = document['verified']
  raise CheckFailed, "#{PREMISE_FILE} has no verified count" unless verified.is_a?(Integer)

  verified
end

def benchmark_budgets(root)
  text = read_text(root, BENCH_FILE)
  raise CheckFailed, "#{BENCH_FILE} is missing" if text.nil?

  budgets = {}
  text.each_line do |raw|
    line = raw.chomp
    next if line.empty? || line.start_with?('#')

    fields = line.split("\t", -1)
    next unless fields.length == 2

    begin
      budgets[fields[0]] = Integer(fields[1], 10)
    rescue ArgumentError
      raise CheckFailed, "#{BENCH_FILE} has a non-numeric budget: #{line}"
    end
  end
  budgets
end

def ci_jobs(root)
  text = read_text(root, CI_FILE)
  raise CheckFailed, "#{CI_FILE} is missing" if text.nil?

  jobs = []
  inside = false
  text.each_line do |raw|
    line = raw.chomp
    if line =~ /^jobs:\s*$/
      inside = true
      next
    end
    break if inside && line =~ /^\S/

    match = line.match(/^  ([A-Za-z0-9_-]+):\s*$/)
    jobs << match[1] if inside && match
  end
  raise CheckFailed, "#{CI_FILE} has no jobs" if jobs.empty?

  jobs.uniq
end

def audited_theorems(root)
  text = read_text(root, AUDIT_FILE)
  raise CheckFailed, "#{AUDIT_FILE} is missing" if text.nil?

  names = text.each_line.map(&:strip).reject { |line| line.empty? || line.start_with?('#') }.uniq
  raise CheckFailed, "#{AUDIT_FILE} is empty" if names.empty?

  lean_text = walk_files(root).select { |relative| File.extname(relative) == '.lean' }
                              .map { |relative| read_text(root, relative) || '' }.join("\n")
  missing = names.reject { |name| lean_text =~ /\btheorem\s+#{Regexp.escape(name)}\b/ }
  raise CheckFailed, "audited theorems are missing: #{missing.sort.join(', ')}" unless missing.empty?

  names
end

def read_text(root, relative)
  path = File.join(root.to_s, relative.to_s)
  return nil unless File.file?(path)

  File.read(path, encoding: 'UTF-8', invalid: :replace, undef: :replace)
end

def required_files(base, merged, failures)
  base_files = walk_files(base)
  merged_files = walk_files(merged)
  missing = base_files.select do |relative|
    next false unless relative.start_with?(*REQUIRED_PREFIXES) || REQUIRED_ROOT_DOCS.include?(relative)

    !merged_files.include?(relative)
  end
  return if missing.empty?

  failures << "removed guarded files: #{missing.sort.join(', ')}"
end

def walk_files(root)
  root_path = Pathname.new(root.to_s)
  files = []
  Find.find(root_path.to_s) do |path|
    basename = File.basename(path)
    if File.directory?(path)
      Find.prune if basename == '.git'
      next
    end
    next unless File.file?(path)

    files << Pathname.new(path).relative_path_from(root_path).to_s
  end
  files
end

def write_fixture(root, overrides = {})
  files = {
    'spec/sample_spec.cr' => "it \"works\" do\nend\nit \"also\" do\nend\n",
    'lean/Tartan.lean' => "theorem audited_ok : True := trivial\ntheorem second_ok : True := trivial\n",
    'scripts/audited_theorems.txt' => "audited_ok\nsecond_ok\n",
    '.tartan/coverage-baseline.json' => '{"summary":{"proven":10,"effective_proven_ratio":0.5}}',
    'scripts/benchmarks.txt' => "lean_cold_ms\t100\n",
    'scripts/premise_digests.json' => '{"verified":1,"entries":[]}',
    '.github/workflows/ci.yml' => "jobs:\n  build:\n    runs-on: ubuntu-latest\n",
    'scripts/held_verdicts.txt' => "lib/a.rb\tA#x\tproven\n",
    'scripts/known_holes.txt' => "holes\t0\n",
    'README.md' => "readme\n"
  }.merge(overrides)
  files.each do |relative, content|
    next if content.nil?

    path = File.join(root.to_s, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end
end

exit main if $PROGRAM_NAME == __FILE__
