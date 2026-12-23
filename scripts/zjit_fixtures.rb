#!/usr/bin/env ruby
# frozen_string_literal: true

# Generate real ZJIT HIR dumps for the JIT corpus and pass each one through
# `tartan zjit-audit`. No captured dump is committed: every dump is produced
# by the Ruby on this machine and deleted afterwards.
require 'json'
require 'open3'
require 'optparse'
require 'tempfile'
require 'tmpdir'

Options = Struct.new(:ruby, :bin, :corpus_dir, :json, :fail_on_candidate, :require_zjit,
                     keyword_init: true)

define_method(:default_options, lambda do
  Options.new(ruby: ENV['RUBY'] || 'ruby', bin: './bin/tartan', corpus_dir: 'corpus/jit',
              json: false, fail_on_candidate: false, require_zjit: false)
end)

define_method(:add_options, lambda do |opts, options|
  opts.on('--ruby PATH', 'Ruby binary with ZJIT') { |value| options.ruby = value }
  opts.on('--bin PATH', 'tartan binary') { |value| options.bin = value }
  opts.on('--corpus-dir DIR', 'Directory containing the fixtures') { |value| options.corpus_dir = value }
  opts.on('--json', 'Emit a JSON report') { options.json = true }
  opts.on('--fail-on-candidate', 'Exit 1 when zjit-audit reports a candidate') { options.fail_on_candidate = true }
  opts.on('--require-zjit', 'Fail instead of skipping when ZJIT is unavailable') { options.require_zjit = true }
end)

define_method(:parse_options, lambda do |argv|
  options = default_options
  parser = OptionParser.new do |opts|
    opts.banner = 'Usage: ruby scripts/zjit_fixtures.rb [options]'
    add_options(opts, options)
  end
  parser.parse!(argv)
  options
end)

define_method(:zjit_available?, lambda do |ruby|
  out, _, status = Open3.capture3(
    ruby, '--zjit', '-e',
    "print(defined?(RubyVM::ZJIT) && RubyVM::ZJIT.respond_to?(:enabled?) && RubyVM::ZJIT.enabled? ? 'yes' : 'no')"
  )
  status.success? && out.strip == 'yes'
rescue StandardError
  false
end)

define_method(:dump_for, lambda do |ruby, fixture|
  Open3.capture3(ruby, '--disable-gems', '--zjit', '--zjit-call-threshold=1', '--zjit-dump-hir', fixture)
end)

define_method(:audit, lambda do |bin, dump_path|
  out, err, status = Open3.capture3(bin, 'zjit-audit', '--format', 'json', dump_path)
  { document: JSON.parse(out), exit_code: status.exitstatus, stderr: err }
rescue JSON::ParserError => e
  { document: nil, exit_code: nil, stderr: e.message }
end)

define_method(:check, lambda do |bin|
  return "tartan binary #{bin} does not exist" unless File.executable?(bin)

  nil
end)

define_method(:corpus_fixtures, lambda do |corpus_dir|
  Dir.glob(File.join(corpus_dir, '*.rb')).sort
end)

define_method(:source_problem, lambda do |source, source_error, source_status|
  return nil unless source.empty?

  "no HIR dump (exit #{source_status.exitstatus}: #{source_error.lines.last(2).join.strip})"
end)

define_method(:audit_problem, lambda do |result, functions|
  return 'audit parsed no functions' if functions.zero?

  return nil if [0, 1].include?(result[:exit_code])

  "audit exited #{result[:exit_code]}: #{result[:stderr].lines.last(2).join.strip}"
end)

define_method(:audit_counts, lambda do |result|
  document = result[:document]
  return [0, 0] unless document

  [document['functions'].size, document['candidates'].size]
end)

define_method(:fixture_row, lambda do |options, dir, fixture|
  stem = File.basename(fixture, '.rb')
  source, source_error, source_status = dump_for(options.ruby, fixture)
  dump_path = File.join(dir, "#{stem}.hir")
  File.write(dump_path, source)
  result = audit(options.bin, dump_path)
  functions, candidates = audit_counts(result)
  problem = source_problem(source, source_error, source_status) || audit_problem(result, functions)
  { fixture: stem, functions: functions, candidates: candidates, problem: problem }
end)

define_method(:collect_rows, lambda do |options, corpus|
  Dir.mktmpdir('tartan-zjit-fixtures') do |dir|
    corpus.map { |fixture| fixture_row(options, dir, fixture) }
  end
end)

define_method(:print_table, lambda do |rows|
  puts 'fixture                          functions candidates  result'
  rows.each do |row|
    puts format('%-32s %-9s %-11s %s', row[:fixture], row[:functions], row[:candidates],
                row[:problem] ? "FAIL: #{row[:problem]}" : 'ok')
  end
end)

define_method(:print_report, lambda do |options, rows, problems, candidates|
  if options.json
    puts JSON.pretty_generate(fixtures: rows, candidates: candidates.map { |row| row[:fixture] })
    return
  end
  print_table(rows)
  candidates.each { |row| warn "candidate: #{row[:fixture]} (#{row[:candidates]})" }
  puts "\nzjit fixtures: #{rows.size} dumps, #{problems.size} failures, #{candidates.size} fixtures with candidates"
end)

define_method(:unavailable_exit, lambda do |options|
  if options.require_zjit
    warn "zjit fixtures: ZJIT is not available on #{options.ruby}"
    return 1
  end
  puts "zjit fixtures: ZJIT is not available on #{options.ruby}; runtime dump check skipped"
  0
end)

define_method(:prepare_run, lambda do |options|
  binary_problem = check(options.bin)
  if binary_problem
    warn "zjit fixtures: #{binary_problem}"
    return 2
  end
  return unavailable_exit(options) unless zjit_available?(options.ruby)

  nil
end)

define_method(:result_exit, lambda do |options, problems, candidates|
  return 1 unless problems.empty?
  return 1 if options.fail_on_candidate && !candidates.empty?

  0
end)

define_method(:run, lambda do |options, corpus|
  problem = prepare_run(options)
  return problem if problem

  rows = collect_rows(options, corpus)
  problems = rows.select { |row| row[:problem] }
  candidates = rows.select { |row| row[:candidates].positive? }
  print_report(options, rows, problems, candidates)
  result_exit(options, problems, candidates)
end)

define_method(:main, lambda do |argv|
  options = parse_options(argv)
  corpus = corpus_fixtures(options.corpus_dir)
  if corpus.empty?
    warn "zjit fixtures: no fixtures found in #{options.corpus_dir}"
    return 2
  end
  run(options, corpus)
end)

exit(main(ARGV)) if $PROGRAM_NAME == __FILE__
