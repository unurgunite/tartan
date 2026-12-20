#!/usr/bin/env ruby
# frozen_string_literal: true

# Generate real ZJIT HIR dumps for the JIT corpus and pass each one through
# `tartan zjit-audit`. No captured dump is committed: every dump is produced
# by the Ruby on this machine and deleted afterwards.
require "json"
require "open3"
require "optparse"
require "tempfile"
require "tmpdir"

Options = Struct.new(:ruby, :bin, :corpus_dir, :json, :fail_on_candidate, :require_zjit,
                     keyword_init: true)

def parse_options(argv)
  options = Options.new(ruby: ENV["RUBY"] || "ruby", bin: "./bin/tartan", corpus_dir: "corpus/jit",
                        json: false, fail_on_candidate: false, require_zjit: false)
  parser = OptionParser.new do |opts|
    opts.banner = "Usage: ruby scripts/zjit_fixtures.rb [options]"
    opts.on("--ruby PATH", "Ruby binary with ZJIT") { |value| options.ruby = value }
    opts.on("--bin PATH", "tartan binary") { |value| options.bin = value }
    opts.on("--corpus-dir DIR", "Directory containing the fixtures") { |value| options.corpus_dir = value }
    opts.on("--json", "Emit a JSON report") { options.json = true }
    opts.on("--fail-on-candidate", "Exit 1 when zjit-audit reports a candidate") { options.fail_on_candidate = true }
    opts.on("--require-zjit", "Fail instead of skipping when ZJIT is unavailable") { options.require_zjit = true }
  end
  parser.parse!(argv)
  options
end

def zjit_available?(ruby)
  out, _, status = Open3.capture3(
    ruby, "--zjit", "-e",
    "print(defined?(RubyVM::ZJIT) && RubyVM::ZJIT.respond_to?(:enabled?) && RubyVM::ZJIT.enabled? ? 'yes' : 'no')"
  )
  status.success? && out.strip == "yes"
rescue StandardError
  false
end

def dump_for(ruby, fixture)
  out, err, status = Open3.capture3(
    ruby, "--disable-gems", "--zjit", "--zjit-call-threshold=1", "--zjit-dump-hir", fixture
  )
  [out, err, status]
end

def audit(bin, dump_path)
  out, err, status = Open3.capture3(bin, "zjit-audit", "--format", "json", dump_path)
  parsed = JSON.parse(out)
  { document: parsed, exit_code: status.exitstatus, stderr: err }
rescue JSON::ParserError => error
  { document: nil, exit_code: nil, stderr: error.message }
end

def check(bin)
  return "tartan binary #{bin} does not exist" unless File.executable?(bin)

  nil
end

def main(argv)
  options = parse_options(argv)
  corpus = Dir.glob(File.join(options.corpus_dir, "*.rb")).sort
  if corpus.empty?
    warn "zjit fixtures: no fixtures found in #{options.corpus_dir}"
    return 2
  end
  binary_problem = check(options.bin)
  if binary_problem
    warn "zjit fixtures: #{binary_problem}"
    return 2
  end

  unless zjit_available?(options.ruby)
    if options.require_zjit
      warn "zjit fixtures: ZJIT is not available on #{options.ruby}"
      return 1
    end
    puts "zjit fixtures: ZJIT is not available on #{options.ruby}; runtime dump check skipped"
    return 0
  end

  rows = Dir.mktmpdir("tartan-zjit-fixtures") do |dir|
    corpus.map do |fixture|
      stem = File.basename(fixture, ".rb")
      source, source_error, source_status = dump_for(options.ruby, fixture)
      dump_path = File.join(dir, "#{stem}.hir")
      File.write(dump_path, source)
      result = audit(options.bin, dump_path)
      functions = result[:document] ? result[:document]["functions"].size : 0
      candidates = result[:document] ? result[:document]["candidates"].size : 0
      problem = if source.empty?
                  "no HIR dump (exit #{source_status.exitstatus}: #{source_error.lines.last(2).join.strip})"
                elsif functions.zero?
                  "audit parsed no functions"
                elsif ![0, 1].include?(result[:exit_code])
                  "audit exited #{result[:exit_code]}: #{result[:stderr].lines.last(2).join.strip}"
                end
      { fixture: stem, functions: functions, candidates: candidates, problem: problem }
    end
  end

  problems = rows.select { |row| row[:problem] }
  candidates = rows.select { |row| row[:candidates].positive? }
  if options.json
    puts JSON.pretty_generate(fixtures: rows, candidates: candidates.map { |row| row[:fixture] })
  else
    puts format("%-32s %-9s %-11s %s", "fixture", "functions", "candidates", "result")
    rows.each do |row|
      puts format("%-32s %-9s %-11s %s",
                  row[:fixture], row[:functions], row[:candidates],
                  row[:problem] ? "FAIL: #{row[:problem]}" : "ok")
    end
    candidates.each { |row| warn "candidate: #{row[:fixture]} (#{row[:candidates]})" }
    puts "\nzjit fixtures: #{rows.size} dumps, #{problems.size} failures, #{candidates.size} fixtures with candidates"
  end

  return 1 unless problems.empty?
  return 1 if options.fail_on_candidate && !candidates.empty?

  0
end

exit(main(ARGV)) if $PROGRAM_NAME == __FILE__
