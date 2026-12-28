#!/usr/bin/env ruby
# frozen_string_literal: true

# Run the real corpus/jit fixtures under YARV and YJIT, require a matching
# Lean model case for each fixture, and report any behavioural discrepancy as
# a candidate with the command to reproduce it.
require 'json'
require 'open3'
require 'optparse'
require 'tempfile'
require 'timeout'
require 'tmpdir'

# Every fixture under corpus/jit maps to a named theorem in
# lean/Tartan/Tests/YjitFixtures.lean. Adding a fixture without a model case
# fails this check rather than silently growing an untracked corpus.
MODELS = {
  'bignum_ivar_in_loop' => 'Fixnum guard side-exits on a heap integer',
  'block_break_in_hot_loop' => 'Array receiver guard in a hot loop',
  'case_class_transition' => 'String guard narrows a warmed class dispatch',
  'constant_ic_redefinition' => 'Constant redefinition invalidates the block',
  'constant_string_then_int' => 'String constant becomes an Integer',
  'fixnum_overflow_guard' => 'Fixnum arithmetic side-exits on overflow',
  'freeze_guard_bypass' => 'Frozen Array keeps the nominal Array contract',
  'frozen_string_after_warm' => 'Frozen String keeps the nominal String contract',
  'hash_shape_migration' => 'Hash shape migration keeps the Hash type',
  'ic_invalidation_prepend' => 'Prepended method invalidates inline caches',
  'ic_polymorphic_transition' => 'Polymorphic call site widens from unknown',
  'ivar_narrowing_side_effect' => 'Nil ivar side-exits the Fixnum guard',
  'ivar_shape_pollution' => 'Bare TArray side-exits a class-exact CArray guard',
  'jit_side_exit_ensure' => 'Exception side exit keeps the block invariant',
  'nil_after_warm_arithmetic' => 'Warmed ivar becomes nil before arithmetic',
  'shape_growth_after_warm' => 'Shape growth keeps the nominal Hash contract',
  'super_redefinition_after_warm' => 'Superclass redefinition invalidates the block'
}.freeze

WRAPPER = <<~RUBY
  require "json"
  payload = lambda do
    %s
  end
  stats = lambda do
    if defined?(RubyVM::YJIT) && RubyVM::YJIT.respond_to?(:enabled?) && RubyVM::YJIT.enabled?
      s = RubyVM::YJIT.runtime_stats
      {
        compiled: s[:compiled_iseq_count],
        invalidations: s[:invalidation_count],
        method_lookup: s[:invalidate_method_lookup],
        constant: s[:invalidate_constant_state_bump],
        constant_ic: s[:invalidate_constant_ic_fill]
      }
    else
      { compiled: 0, invalidations: 0, method_lookup: 0, constant: 0, constant_ic: 0 }
    end
  rescue StandardError
    { compiled: nil, invalidations: nil, method_lookup: nil, constant: nil, constant_ic: nil }
  end
  begin
    result = payload.call
    observed = stats.call
    STDOUT.puts(JSON.generate(ok: true, result_class: result.class.name,
                              result_inspect: result.inspect.gsub(/0x[0-9a-f]+/, "0xADDR")[0, 160],
                              **observed))
  rescue Exception => error
    observed = stats.call
    STDOUT.puts(JSON.generate(ok: false, error_class: error.class.name,
                              result_inspect: error.message.to_s[0, 160],
                              **observed))
  end
RUBY

Options = Struct.new(:ruby, :corpus_dir, :lean_file, :bin, :json, :fail_on_diff, :fail_on_candidate,
                     :models_only, keyword_init: true)

def main(argv)
  options = parse_options(argv)
  files = fixture_files(options.corpus_dir)
  if files.empty?
    warn "no fixtures found in #{options.corpus_dir}"
    return 2
  end

  model_problems = check_models(files, options.lean_file)
  unless model_problems.empty?
    model_problems.each { |problem| warn "yjit fixtures: #{problem}" }
    return 1
  end
  if options.models_only
    puts "yjit fixtures: #{files.size} model cases linked"
    return 0
  end

  ruby = options.ruby || ENV['RUBY'] || 'ruby'
  audit_available = File.executable?(options.bin)
  warn "yjit fixtures: #{options.bin} not found; skipping yjit-audit" unless audit_available
  rows = Dir.mktmpdir('tartan-yjit-fixtures') do |dir|
    files.map do |path|
      stem = File.basename(path, '.rb')
      yarv = run_fixture(ruby, path, false)
      log_path = File.join(dir, "#{stem}.log")
      yjit = run_fixture(ruby, path, true)
      collect_log(ruby, path, log_path)
      audit = audit_available ? audit_log(options.bin, log_path) : nil
      candidate = fingerprint(yarv) != fingerprint(yjit) || yjit['exit_code'] != 0 ||
                  yjit['compiled'].to_i <= 0
      { fixture: stem, model: MODELS[stem], yarv: yarv, yjit: yjit, candidate: candidate, audit: audit }
    end
  end
  candidates = rows.select { |row| row[:candidate] }
  audited = rows.map { |row| row[:audit] }.compact
  audit_candidates = rows.select { |row| row[:audit] && row[:audit][:candidates].to_i.positive? }
  totals = audit_totals(audited)

  if options.json
    puts JSON.pretty_generate(
      ruby: ruby,
      fixtures: rows.map do |row|
        {
          fixture: row[:fixture], model: row[:model],
          yarv: row[:yarv].slice('ok', 'result_class', 'result_inspect', 'error_class'),
          yjit: row[:yjit].slice('ok', 'result_class', 'result_inspect', 'error_class',
                                 'compiled', 'invalidations', 'method_lookup', 'constant', 'constant_ic'),
          candidate: row[:candidate],
          audit: row[:audit]
        }
      end,
      candidates: candidates.map { |row| row[:fixture] },
      audit: totals
    )
  else
    puts format('%-30s %-6s %-9s %-5s %-5s %-5s %-5s %-5s %s',
                *%w[fixture status compiled inv fn blk cand unp model])
    rows.each do |row|
      yjit = row[:yjit]
      audit = row[:audit]
      puts format('%-30s %-6s %-9s %-5s %-5s %-5s %-5s %-5s %s',
                  row[:fixture], row[:candidate] ? 'DIFF' : 'same',
                  yjit['compiled'], yjit['invalidations'],
                  audit ? audit[:functions] : '-', audit ? audit[:blocks] : '-',
                  audit ? audit[:candidates] : '-', audit ? audit[:unparsed] : '-',
                  row[:model])
    end
    candidates.each do |row|
      warn "\nCANDIDATE #{row[:fixture]}: YARV #{summarize(row[:yarv])} vs YJIT #{summarize(row[:yjit])}"
      warn "  repro: #{ruby} --disable-gems --yjit --yjit-call-threshold=2 " \
           "#{File.join(options.corpus_dir, "#{row[:fixture]}.rb")}"
    end
    audit_candidates.each do |row|
      warn "audit candidate: #{row[:fixture]} (#{row[:audit][:candidates]})"
    end
    puts "\nyjit fixtures: #{rows.size} checked, #{candidates.size} candidates"
    if audit_available
      puts "yjit audit: #{totals[:functions]} functions, #{totals[:blocks]} blocks, " \
           "#{totals[:candidates]} candidates, #{totals[:unparsed]} unparsed"
    end
  end
  return 1 if options.fail_on_diff && !candidates.empty?
  return 1 if options.fail_on_candidate && !audit_candidates.empty?

  0
end

def parse_options(argv)
  options = Options.new(ruby: nil, corpus_dir: 'corpus/jit',
                        lean_file: 'lean/Tartan/Tests/YjitFixtures.lean',
                        bin: './bin/tartan', json: false, fail_on_diff: false,
                        fail_on_candidate: false, models_only: false)
  parser = OptionParser.new do |opts|
    opts.banner = 'Usage: ruby scripts/yjit_fixtures.rb [options]'
    opts.on('--ruby PATH', 'Ruby binary to run the fixtures with') { |value| options.ruby = value }
    opts.on('--corpus-dir DIR', 'Directory containing the real fixtures') { |value| options.corpus_dir = value }
    opts.on('--lean-file PATH', 'Lean file with fixture_<stem> cases') { |value| options.lean_file = value }
    opts.on('--bin PATH', 'tartan binary used for yjit-audit') { |value| options.bin = value }
    opts.on('--json', 'Emit a JSON report') { options.json = true }
    opts.on('--fail-on-diff', 'Exit 1 on a YARV/YJIT discrepancy') { options.fail_on_diff = true }
    opts.on('--fail-on-candidate', 'Exit 1 when yjit-audit reports a candidate') { options.fail_on_candidate = true }
    opts.on('--models-only', 'Check fixture/model wiring without running Ruby') { options.models_only = true }
  end
  parser.parse!(argv)
  options
end

def fixture_files(dir)
  Dir.glob(File.join(dir, '*.rb'))
end

def check_models(files, lean_file)
  problems = []
  stems = files.map { |path| File.basename(path, '.rb') }
  stems.each do |stem|
    problems << "fixture #{stem}.rb has no entry in scripts/yjit_fixtures.rb" unless MODELS.key?(stem)
  end
  MODELS.each_key do |stem|
    unless stems.include?(stem)
      problems << "model case #{stem} has no fixture in #{File.dirname(files.first || 'corpus/jit')}"
    end
  end
  unless File.file?(lean_file)
    problems << "Lean fixture file #{lean_file} does not exist"
    return problems
  end
  text = File.read(lean_file, encoding: Encoding::UTF_8)
  stems.each do |stem|
    pattern = /^\s*theorem\s+fixture_#{Regexp.escape(stem)}\b/
    problems << "Lean file #{lean_file} has no theorem fixture_#{stem}" unless text.match?(pattern)
  end
  problems
end

def run_fixture(ruby, fixture, yjit)
  code = File.read(fixture, encoding: Encoding::UTF_8)
  Tempfile.create(['yjit_fixture_', '.rb']) do |file|
    file.write(format(WRAPPER, code))
    file.flush
    flags = ['--disable-gems']
    flags += ['--yjit', '--yjit-call-threshold=2'] if yjit
    capture(ruby, flags, file.path)
  end
end

def collect_log(ruby, fixture, log_path)
  Open3.capture3(ruby, '--disable-gems', '--yjit', '--yjit-call-threshold=2',
                 "--yjit-log=#{log_path}", fixture)
  File.write(log_path, '') unless File.exist?(log_path)
end

def audit_log(bin, log_path)
  out, err, status = Open3.capture3(bin, 'yjit-audit', '--format', 'json', log_path)
  document = JSON.parse(out)
  {
    functions: document['functions'].size,
    blocks: document['blocks'].size,
    candidates: document['candidates'].size,
    unparsed: document['unparsed'],
    exit_code: status.exitstatus,
    stderr: err
  }
rescue JSON::ParserError => error
  { functions: 0, blocks: 0, candidates: 0, unparsed: 0, exit_code: nil, stderr: error.message }
end

def capture(ruby, flags, path)
  out, err, status = Timeout.timeout(20) { Open3.capture3(ruby, *flags, path) }
  parsed = JSON.parse(out.lines.last.to_s)
  parsed.merge('exit_code' => status.exitstatus, 'stderr' => err.lines.last(4).join)
rescue Timeout::Error
  { 'ok' => false, 'error_class' => 'TIMEOUT', 'result_class' => nil, 'result_inspect' => nil,
    'compiled' => 0, 'invalidations' => 0, 'exit_code' => nil, 'stderr' => '' }
rescue StandardError => error
  { 'ok' => false, 'error_class' => 'NO_OBSERVATION', 'result_class' => nil,
    'result_inspect' => error.message[0, 160], 'compiled' => 0, 'invalidations' => 0,
    'exit_code' => nil, 'stderr' => '' }
end

def fingerprint(observation)
  [observation['ok'], observation['result_class'], observation['result_inspect'],
   observation['error_class']]
end

def audit_totals(audited)
  {
    functions: audited.sum { |row| row[:functions].to_i },
    blocks: audited.sum { |row| row[:blocks].to_i },
    candidates: audited.sum { |row| row[:candidates].to_i },
    unparsed: audited.sum { |row| row[:unparsed].to_i }
  }
end

def summarize(observation)
  if observation['ok']
    "#{observation['result_class']}(#{observation['result_inspect']})"
  else
    "RAISE #{observation['error_class']}: #{observation['result_inspect']}"
  end
end

exit(main(ARGV)) if $PROGRAM_NAME == __FILE__
