#!/usr/bin/env ruby
# frozen_string_literal: true

# Compares TARTAN's proven primitive types with what CRuby actually returns.
#
# Runs against a pinned CRuby source tree (fetched into a cache, never committed):
# a small selection of Ruby files under lib/ is verified with `tartan coverage`,
# every proven method whose parameters and return type are primitives is called
# with values generated from those types, and the observed result class is
# compared with the proven one.
#
#   ruby scripts/check_cruby_corpus.rb --fetch            # download the pinned tag
#   ruby scripts/check_cruby_corpus.rb                    # run on the cached tree
#   ruby scripts/check_cruby_corpus.rb --check            # compare with the baseline
#   ruby scripts/check_cruby_corpus.rb --self-test        # expect a caught disagreement

require_relative 'cruby_corpus_support'

USAGE = 'usage: check_cruby_corpus.rb [--fetch] [--corpus DIR] [--limit N] [--max-bytes N] [--check] ' \
        '[--write-baseline] [--write-verdicts] [--self-test] [--json]'
DEFAULT_OPTIONS = {
  limit: 120, max_bytes: 12_000, json: false, check: false, self_test: false,
  fetch: false, mutate: false, write: false, write_verdicts: false, corpus: nil
}.freeze
BOOLEAN_FLAGS = {
  '--fetch' => :fetch, '--json' => :json, '--check' => :check, '--write-baseline' => :write,
  '--write-verdicts' => :write_verdicts, '--self-test' => :self_test, '--mutate' => :mutate
}.freeze

define_method(:parse_arguments, lambda do |argv|
  options = DEFAULT_OPTIONS.dup
  remaining = argv.dup
  until remaining.empty?
    code = parse_flag(remaining.shift, remaining, options)
    return [options, code] if code
  end
  [options, nil]
end)

define_method(:parse_flag, lambda do |flag, remaining, options|
  return apply_boolean(flag, options) if BOOLEAN_FLAGS.key?(flag)
  return apply_value(flag, remaining, options) if %w[--limit --max-bytes --corpus].include?(flag)
  return help_code if %w[-h --help].include?(flag)

  warn "cruby_corpus: unknown option #{flag}"
  2
end)

define_method(:apply_boolean, lambda do |flag, options|
  options[BOOLEAN_FLAGS.fetch(flag)] = true
  nil
end)

define_method(:apply_value, lambda do |flag, remaining, options|
  value = remaining.shift
  if flag == '--corpus'
    options[:corpus] = value
  elsif flag == '--limit'
    options[:limit] = Integer(value.to_s, exception: false) || 120
  else
    options[:max_bytes] = Integer(value.to_s, exception: false) || 12_000
  end
  nil
end)

define_method(:help_code, lambda do
  puts USAGE
  0
end)

define_method(:environment_problem, lambda do |options|
  return binary_problem unless File.executable?(TARTAN_BIN)

  options[:corpus] ||= options[:fetch] ? fetch_corpus(TAG) : default_corpus
  return tree_problem(options[:corpus]) unless Dir.exist?(File.join(options[:corpus], 'lib'))

  nil
end)

define_method(:binary_problem, lambda do
  warn "cruby_corpus: tartan binary not found at #{TARTAN_BIN}"
  2
end)

define_method(:default_corpus, lambda do
  File.join(CACHE_DIR, "ruby-#{TAG.delete_prefix('v')}")
end)

define_method(:tree_problem, lambda do |root|
  warn "cruby_corpus: no CRuby tree at #{root}; pass --fetch to download #{TAG}"
  2
end)

define_method(:self_test_result, lambda do |results|
  if results[:disagreement].empty?
    warn 'cruby_corpus self-test: the harness did not catch the injected mutation'
    return 1
  end
  failure = self_test_registries_result
  return failure if failure

  puts "cruby_corpus self-test: disagreement caught (#{results[:disagreement].first})"
  puts 'cruby_corpus self-test: held verdicts and known holes caught their mutations'
  0
end)

define_method(:self_test_registries_result, lambda do
  self_test_registries
  nil
rescue RuntimeError => e
  warn "cruby_corpus self-test: #{e.message}"
  1
end)

define_method(:write_result, lambda do |options, results|
  if options[:write]
    puts "cruby_corpus: wrote #{write_baseline(results)}"
    return 0
  end
  return nil unless options[:write_verdicts]

  path = write_held(results[:verdicts])
  proven = results[:verdicts].count { |_key, verdict| verdict == 'proven' }
  puts "cruby_corpus: wrote #{path} (#{proven} proven)"
  0
end)

define_method(:report, lambda do |results, count, json|
  return puts(JSON.pretty_generate(json_report(results, count))) if json

  puts "cruby_corpus: tag=#{TAG} files=#{count} agreement=#{results[:agreement].size} " \
       "disagreement=#{results[:disagreement].size} unsupported=#{results[:unsupported].size}"
  results[:disagreement].each { |line| puts "  disagreement: #{line}" }
end)

define_method(:json_report, lambda do |results, count|
  {
    tag: TAG, files: count, agreement: results[:agreement].size,
    disagreement: results[:disagreement].size, unsupported: results[:unsupported].size,
    disagreements: results[:disagreement], unsupported_methods: results[:unsupported].first(20)
  }
end)

define_method(:final_exit, lambda do |options, results|
  return 1 unless results[:disagreement].empty?
  return 0 unless options[:check]

  problems = compare(results)
  problems.each { |problem| warn "cruby_corpus: #{problem}" }
  problems.empty? ? 0 : 1
end)

define_method(:perform, lambda do |options|
  problem = environment_problem(options)
  return problem if problem

  files = corpus_files(options[:corpus], options[:limit], options[:max_bytes])
  results = run(files, options[:corpus], options[:mutate] || options[:self_test])
  return self_test_result(results) if options[:self_test]

  write_code = write_result(options, results)
  return write_code if write_code

  report(results, files.size, options[:json])
  final_exit(options, results)
end)

define_method(:main, lambda do |argv|
  options, code = parse_arguments(argv)
  return code if code

  perform(options)
end)

exit(main(ARGV))
