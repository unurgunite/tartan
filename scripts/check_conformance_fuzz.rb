#!/usr/bin/env ruby
# frozen_string_literal: true

# Fuzzes small typed Ruby programs against TARTAN and the real Ruby runtime.
#
# Each generated program is a method over primitive parameters (`a` Integer,
# `s` String) built from the arithmetic, comparison, branch and collection
# operations the bundled core contracts model. The generator declares the
# expression's own type most of the time and mutates the declaration on some
# cases, so both honest declarations and wrong ones are exercised.
#
# A case is classified from the TARTAN verdict and the classes Ruby actually
# returned for a small input grid:
#
#   proven  + runtime violates the declaration  -> divergence (shrink it)
#   refuted + runtime violates the declaration  -> agreement
#   proven  + runtime conforms                  -> agreement
#   refuted + runtime conforms                  -> unconfirmed refutation
#   cutoff / conditional / error                -> unsupported (not agreement)
#
# A divergence is shrunk by replacing subexpressions with simpler ones and
# inputs with simpler values until it stops reproducing. The minimum is written
# to the fixtures directory, named by behaviour, never by a tracker number.
#
# Exit codes: 0 no divergence, 1 a divergence was found, 2 option or execution
# error.

require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'optparse'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
DEFAULT_TARTAN = ENV.fetch('TARTAN_BIN', File.join(ROOT, 'bin', 'tartan'))
DEFAULT_RUBY = ENV.fetch('RUBY_BIN', 'ruby')
DEFAULT_FIXTURES = File.join(ROOT, 'spec', 'fixtures', 'conformance_fuzz')

TYPE_NAMES = { int: 'Integer', bool: 'Bool', string: 'String' }.freeze
ACCEPTED_CLASSES = {
  'Integer' => %w[Integer],
  'Bool' => %w[TrueClass FalseClass],
  'String' => %w[String]
}.freeze
INPUT_POOL = {
  'a' => [0, 1, -1, 2],
  's' => ['', 'a', 'xy']
}.freeze
COMPARISONS = %w[< <= > >= == !=].freeze
BOOL_OPS = %w[& | ^].freeze
INT_METHODS = %w[abs succ pred].freeze
STRING_METHODS = %w[upcase downcase strip reverse].freeze
STRING_PREDICATES = %w[empty? include? start_with? end_with? match?].freeze
ARRAY_METHODS = %w[size empty?].freeze
HASH_METHODS = %w[size empty?].freeze
HELPER_CLASS = <<~RUBY
  class Helper
    def identity(v)
      v
    end
  end

RUBY

# Generates small typed expressions and the input rows they are run on.
module Generator
  module_function

  def program(rng)
    roll = rng.rand(10)
    if roll.zero?
      # A mixed branch is outside the emitter's rule set: the verdict is a
      # cutoff even when the runtime disagrees with the declaration.
      return {
        expr: [:if, bool_expr(rng, 2), int_expr(rng, 2), string_expr(rng, 2)],
        declared: 'Integer'
      }
    end
    if roll == 1
      # A call through a helper class exercises class dispatch; TARTAN
      # reports it as an open premise instead of proving or refuting it.
      return { expr: [:helper, int_expr(rng, 2)], declared: 'Integer' }
    end

    type = %i[int bool string][rng.rand(3)]
    declared = TYPE_NAMES.fetch(type)
    declared = (TYPE_NAMES.values - [declared]).sample(random: rng) if rng.rand(4).zero?
    { expr: expr(rng, type, 3), declared: declared }
  end

  def inputs(rng)
    Array.new(3) do
      { 'a' => INPUT_POOL['a'].sample(random: rng), 's' => INPUT_POOL['s'].sample(random: rng) }
    end.uniq
  end

  def int_expr(rng, depth)
    case rng.rand(9)
    when 0 then leaf(rng, :int)
    when 1 then [:bin, %w[+ - *].sample(random: rng), expr(rng, :int, depth - 1), expr(rng, :int, depth - 1)]
    when 2 then [:call, expr(rng, :int, depth - 1), INT_METHODS.sample(random: rng), []]
    when 3 then [:call, array_expr(rng, depth - 1), 'size', []]
    when 4 then [:call, hash_expr(rng, depth - 1), 'size', []]
    when 5 then [:call, expr(rng, :string, depth - 1), 'bytesize', []]
    when 6 then [:call, expr(rng, :string, depth - 1), 'count', [expr(rng, :string, depth - 1)]]
    when 7 then [:rescue, expr(rng, :int, depth - 1), expr(rng, :int, depth - 1)]
    else [:if, expr(rng, :bool, depth - 1), expr(rng, :int, depth - 1), expr(rng, :int, depth - 1)]
    end
  end

  def array_expr(rng, depth)
    elements = Array.new(1 + rng.rand(2)) { expr(rng, :int, depth - 1) }
    [:array, elements]
  end

  def hash_expr(rng, depth)
    pairs = Array.new(1 + rng.rand(2)) { [expr(rng, :string, depth - 1), expr(rng, :int, depth - 1)] }
    [:hash, pairs]
  end

  def bool_expr(rng, depth)
    case rng.rand(10)
    when 0 then [:bin, COMPARISONS.sample(random: rng), expr(rng, :int, depth - 1), expr(rng, :int, depth - 1)]
    when 1 then [:bin, %w[== !=].sample(random: rng), expr(rng, :string, depth - 1), expr(rng, :string, depth - 1)]
    when 2 then [:not, expr(rng, :bool, depth - 1)]
    when 3 then [:bin, BOOL_OPS.sample(random: rng), expr(rng, :bool, depth - 1), expr(rng, :bool, depth - 1)]
    when 4 then [:call, array_expr(rng, depth - 1), 'empty?', []]
    when 5 then [:call, array_expr(rng, depth - 1), 'include?', [expr(rng, :int, depth - 1)]]
    when 6 then [:call, hash_expr(rng, depth - 1), 'key?', [expr(rng, :string, depth - 1)]]
    when 7 then [:call, hash_expr(rng, depth - 1), 'empty?', []]
    when 8 then [:any, array_expr(rng, depth - 1), COMPARISONS.sample(random: rng), expr(rng, :int, depth - 1)]
    else string_predicate(rng, depth)
    end
  end

  def string_predicate(rng, depth)
    method = STRING_PREDICATES.sample(random: rng)
    args = method == 'empty?' ? [] : [leaf(rng, :string)]
    [:call, expr(rng, :string, depth - 1), method, args]
  end

  def expr(rng, type, depth)
    return leaf(rng, type) if depth <= 0

    case type
    when :int then int_expr(rng, depth)
    when :bool then bool_expr(rng, depth)
    else string_expr(rng, depth)
    end
  end

  def string_expr(rng, depth)
    case rng.rand(5)
    when 0 then leaf(rng, :string)
    when 1 then [:bin, '+', expr(rng, :string, depth - 1), expr(rng, :string, depth - 1)]
    when 2 then [:call, expr(rng, :string, depth - 1), STRING_METHODS.sample(random: rng), []]
    else [:if, expr(rng, :bool, depth - 1), expr(rng, :string, depth - 1), expr(rng, :string, depth - 1)]
    end
  end

  def leaf(rng, type)
    case type
    when :int
      rng.rand(3).zero? ? [:var, 'a'] : [:lit, [-1, 0, 1, 2].sample(random: rng)]
    when :bool
      [:lit, rng.rand(2).zero?]
    else
      rng.rand(3).zero? ? [:var, 's'] : [:lit, ['', 'a', 'xy'].sample(random: rng)]
    end
  end
end

# Renders a generated program and its declarations JSON.
module Render
  module_function

  def program(program)
    helper = helper?(program[:expr]) ? HELPER_CLASS : ''
    "#{helper}class Generated\n  def f(a, s)\n    #{expr(program[:expr])}\n  end\nend\n"
  end

  def helper?(node)
    return false unless node.is_a?(Array)

    node[0] == :helper || node.any? { |child| child.is_a?(Array) && helper?(child) }
  end

  def expr(node)
    case node[0]
    when :lit then literal(node[1])
    when :var then node[1]
    when :not then "(!#{expr(node[1])})"
    when :bin then "(#{expr(node[2])} #{node[1]} #{expr(node[3])})"
    when :call
      args = node[3].map { |arg| expr(arg) }.join(', ')
      "#{expr(node[1])}.#{node[2]}(#{args})"
    when :if then "(if #{expr(node[1])} then #{expr(node[2])} else #{expr(node[3])} end)"
    when :array then "[#{node[1].map { |element| expr(element) }.join(', ')}]"
    when :hash
      pairs = node[1].map { |key, value| "#{expr(key)} => #{expr(value)}" }.join(', ')
      "{#{pairs}}"
    when :any then "#{expr(node[1])}.any? { |x| x #{node[2]} #{expr(node[3])} }"
    when :rescue
      "(begin\n#{expr(node[1])}\nrescue StandardError\n#{expr(node[2])}\nend)"
    when :helper then "Helper.new.identity(#{expr(node[1])})"
    else raise "unknown node #{node[0]}"
    end
  end

  def literal(value)
    value.is_a?(String) ? value.inspect : value.to_s
  end

  def declarations(declared, helper: false)
    methods = [{
      'owner' => 'Generated',
      'method' => 'f',
      'class_method' => false,
      'params' => [
        { 'name' => 'a', 'type' => 'Integer', 'kind' => 'required' },
        { 'name' => 's', 'type' => 'String', 'kind' => 'required' }
      ],
      'return_type' => declared
    }]
    if helper
      methods << {
        'owner' => 'Helper',
        'method' => 'identity',
        'class_method' => false,
        'params' => [{ 'name' => 'v', 'type' => 'Integer', 'kind' => 'required' }],
        'return_type' => 'Integer'
      }
    end
    JSON.generate({
                    'schema_version' => 1,
                    'source' => 'conformance-fuzz',
                    'source_version' => 'tartan',
                    'methods' => methods
                  })
  end
end

# Minimises an expression and its inputs while a predicate still holds.
module Shrink
  module_function

  def child_variants(node)
    result = []
    case node[0]
    when :bin
      candidates(node[2]).each { |child| result << [:bin, node[1], child, node[3]] }
      candidates(node[3]).each { |child| result << [:bin, node[1], node[2], child] }
    when :call
      candidates(node[1]).each { |child| result << [:call, child, node[2], node[3]] }
      node[3].each_with_index do |argument, index|
        candidates(argument).each do |child|
          copy = node[3].dup
          copy[index] = child
          result << [:call, node[1], node[2], copy]
        end
      end
    when :any
      candidates(node[1]).each { |child| result << [:any, child, node[2], node[3]] }
      candidates(node[3]).each { |child| result << [:any, node[1], node[2], child] }
    when :rescue
      candidates(node[1]).each { |child| result << [:rescue, child, node[2]] }
      candidates(node[2]).each { |child| result << [:rescue, node[1], child] }
    when :helper
      candidates(node[1]).each { |child| result << [:helper, child] }
    when :if
      result << [:if, [:lit, true], node[2], node[3]]
      result << [:if, [:lit, false], node[2], node[3]]
      candidates(node[1]).each { |child| result << [:if, child, node[2], node[3]] }
      candidates(node[2]).each { |child| result << [:if, node[1], child, node[3]] }
      candidates(node[3]).each { |child| result << [:if, node[1], node[2], child] }
    when :not
      candidates(node[1]).each { |child| result << [:not, child] }
    when :array
      node[1].each_with_index do |element, index|
        candidates(element).each do |child|
          copy = node[1].dup
          copy[index] = child
          result << [:array, copy]
        end
      end
    end
    result
  end

  def both(program, inputs, &)
    program = program(program, inputs, &)
    inputs = inputs(program, inputs, &)
    [program, inputs]
  end

  def program(program, inputs, &reproduces)
    loop do
      smaller = candidates(program[:expr]).find do |expr|
        reproduces.call(program.merge(expr: expr), inputs)
      end
      break unless smaller

      program = program.merge(expr: smaller)
    end
    program
  end

  # Strictly smaller expressions of the same type, in a fixed order.
  def candidates(node)
    return [] if node[0] == :lit

    result = [literal_for(expr_type(node))]
    result.concat(children(node))
    result.concat(child_variants(node))
    result.compact.uniq
  end

  LITERALS = {
    int: [:lit, 0],
    bool: [:lit, false],
    string: [:lit, ''],
    array: [:array, []],
    hash: [:hash, []]
  }.freeze

  def literal_for(type)
    LITERALS[type]
  end

  def children(node)
    case node[0]
    when :bin then [node[2], node[3]].select { |child| expr_type(child) == expr_type(node) }
    when :if then [node[2], node[3]]
    when :rescue then [node[1], node[2]]
    when :helper then [node[1]]
    else []
    end
  end

  def expr_type(node)
    case node[0]
    when :lit then if node[1].is_a?(String)
                     :string
                   else
                     (node[1].is_a?(Integer) ? :int : :bool)
                   end
    when :var then %w[a x].include?(node[1]) ? :int : :string
    when :not, :any then :bool
    when :bin then bin_type(node[1])
    when :call then call_type(node[2])
    when :if then expr_type(node[2])
    when :array then :array
    when :hash then :hash
    when :rescue, :helper then expr_type(node[1])
    end
  end

  def bin_type(operator)
    return :bool if (COMPARISONS + BOOL_OPS).include?(operator)
    return :string if operator == '+'

    :int
  end

  def call_type(method)
    return :int if %w[size bytesize count abs succ pred].include?(method)
    return :string if STRING_METHODS.include?(method)

    :bool
  end

  def inputs(program, inputs, &reproduces)
    loop do
      changed = false
      inputs.each_index do |index|
        smaller = smaller_inputs(inputs[index]).find do |row|
          trial = inputs.dup
          trial[index] = row
          reproduces.call(program, trial)
        end
        next unless smaller

        inputs = inputs.dup
        inputs[index] = smaller
        changed = true
      end
      if inputs.size > 1 && reproduces.call(program, inputs[0..-2])
        inputs = inputs[0..-2]
        changed = true
      end
      break unless changed
    end
    inputs
  end

  def smaller_inputs(row)
    result = []
    INPUT_POOL.each do |name, pool|
      current = pool.index(row[name])
      next unless current

      pool[0...current].each do |value|
        candidate = row.dup
        candidate[name] = value
        result << candidate
      end
    end
    result
  end
end

DRIVER = <<~RUBY
  require 'json'
  load ARGV[0]
  inputs = JSON.parse(ARGV[1])
  results = inputs.map do |row|
    begin
      value = Generated.new.f(row['a'], row['s'])
      { 'class' => value.class.name }
    rescue StandardError => error
      { 'error' => error.class.name }
    end
  end
  puts JSON.generate(results)
RUBY

# Runs generated cases through TARTAN and Ruby and classifies the result.
module Harness
  module_function

  def tartan_verdict(tartan, source, declared, dir)
    path = File.join(dir, 'program.rb')
    declarations = File.join(dir, 'declarations.json')
    File.write(path, source)
    File.write(declarations, Render.declarations(declared, helper: source.include?('class Helper')))
    stdout, _stderr, _status = Open3.capture3(
      tartan, 'verify', path, '--declarations', declarations, '--format', 'json', chdir: ROOT
    )
    report = pick_report(stdout)
    return 'error' unless report

    token = report['verdict'].to_s
    diagnostics = report['diagnostics']
    code = diagnostics.is_a?(Array) && diagnostics.first ? diagnostics.first['code'] : nil
    { 'verdict' => token, 'reason' => (code || token).to_s }
  rescue StandardError
    'error'
  end

  def pick_report(stdout)
    reports = stdout.lines.filter_map do |line|
      JSON.parse(line)
    rescue JSON::ParserError
      nil
    end
    reports.find { |report| JSON.generate(report).include?('Generated#f') } || reports.last
  end

  def audit(seed:, count:, verifier:, ruby:, dir:)
    rng = Random.new(seed)
    verdicts = Hash.new(0)
    agreement = 0
    unsupported = 0
    unconfirmed = 0
    unsupported_reasons = Hash.new(0)
    divergences = []
    cache = {}

    count.times do
      program = Generator.program(rng)
      rows = Generator.inputs(rng)
      source = Render.program(program)
      verdict = cache[[source, program[:declared]]] ||= verifier.call(source, program[:declared])
      token = verdict_of(verdict)
      verdicts[token] += 1
      results = runtime(ruby, source, rows, dir)
      outcome = classify(token, results, program[:declared])
      case outcome
      when :agreement then agreement += 1
      when :unsupported
        unsupported += 1
        unsupported_reasons[reason_of(verdict)] += 1
      when :unconfirmed_refutation then unconfirmed += 1
      when :divergence
        divergences << minimize(program, rows, verifier, ruby, dir)
      end
    end

    unique = divergences.uniq { |divergence| [divergence['kind'], divergence['declared'], divergence['source']] }
    {
      'schema_version' => 1,
      'seed' => seed,
      'count' => count,
      'generated' => count,
      'verdicts' => verdicts.sort.to_h,
      'agreement' => agreement,
      'unsupported' => unsupported,
      'unsupported_reasons' => unsupported_reasons.sort.to_h,
      'unconfirmed_refutations' => unconfirmed,
      'divergences' => unique
    }
  end

  def minimize(program, rows, verifier, ruby, dir)
    reproduces = lambda do |candidate, candidate_inputs|
      source = Render.program(candidate)
      verdict = verifier.call(source, candidate[:declared])
      verdict_of(verdict) == 'proven' &&
        violated?(runtime(ruby, source, candidate_inputs, dir), candidate[:declared])
    end
    minimum, inputs = Shrink.both(program, rows, &reproduces)
    source = Render.program(minimum)
    {
      'kind' => 'proven_violates_runtime',
      'declared' => minimum[:declared],
      'observed' => observed(runtime(ruby, source, inputs, dir)),
      'source' => source,
      'inputs' => inputs
    }
  end

  def verdict_of(value)
    value.is_a?(Hash) ? value['verdict'].to_s : value.to_s
  end

  def runtime(ruby, source, inputs, dir)
    path = File.join(dir, 'program.rb')
    File.write(path, source)
    stdout, stderr, status = Open3.capture3(ruby, '-e', DRIVER, path, JSON.generate(inputs))
    raise "ruby runtime failed: #{stderr.strip}" unless status.success?

    JSON.parse(stdout)
  end

  def classify(verdict, results, declared)
    observed = results.filter_map { |result| result['class'] }
    return :unsupported if observed.empty?

    violated = violated?(results, declared)
    case verdict
    when 'proven'
      violated ? :divergence : :agreement
    when 'refuted'
      violated ? :agreement : :unconfirmed_refutation
    else
      :unsupported
    end
  end

  def reason_of(value)
    value.is_a?(Hash) ? (value['reason'] || value['verdict']).to_s : 'unclassified'
  end

  def violated?(results, declared)
    accepted = ACCEPTED_CLASSES.fetch(declared)
    results.any? { |result| result['class'] && !accepted.include?(result['class']) }
  end

  def observed(results)
    results.filter_map { |result| result['class'] }.uniq.sort
  end

  def write_fixture(dir, divergence)
    FileUtils.mkdir_p(dir)
    name = fixture_name(divergence)
    File.write(File.join(dir, "#{name}.rb"), divergence['source'])
    metadata = {
      'schema_version' => 1,
      'kind' => divergence['kind'],
      'declared' => divergence['declared'],
      'observed' => divergence['observed'],
      'inputs' => divergence['inputs'],
      'declarations' => JSON.parse(Render.declarations(divergence['declared']))
    }
    File.write(File.join(dir, "#{name}.json"), "#{JSON.pretty_generate(metadata)}\n")
    name
  end

  def fixture_name(divergence)
    classes = divergence['observed'].map(&:downcase).join('_')
    behavior = "#{divergence['kind']}_declared_#{divergence['declared'].downcase}_observed_#{classes}"
    digest = Digest::SHA256.hexdigest(divergence['source'])[0, 8]
    "#{behavior}_#{digest}"
  end

  def text_report(report)
    lines = ["conformance-fuzz: seed=#{report['seed']} count=#{report['count']} " \
             "agreement=#{report['agreement']} unsupported=#{report['unsupported']} " \
             "unconfirmed_refutations=#{report['unconfirmed_refutations']} " \
             "divergences=#{report['divergences'].size}"]
    reasons = report['unsupported_reasons']
    lines << "unsupported reasons: #{reasons.map { |code, total| "#{code}=#{total}" }.join(', ')}" unless reasons.empty?
    report['divergences'].each do |divergence|
      lines << "#{divergence['kind']}: declared #{divergence['declared']} " \
               "observed #{divergence['observed'].join(',')} inputs #{JSON.generate(divergence['inputs'])}"
      lines << divergence['source'].lines.map { |line| "  #{line}" }.join.chomp
    end
    "#{lines.join("\n")}\n"
  end
end

def self_test
  rng_a = Random.new(7)
  rng_b = Random.new(7)
  first = Array.new(5) { Generator.program(rng_a) }
  second = Array.new(5) { Generator.program(rng_b) }
  raise 'same seed must generate the same programs' unless first == second

  different = Array.new(5) { Generator.program(Random.new(8)) }
  raise 'different seeds must generate different programs' if first == different

  kinds = []
  walk = lambda do |node|
    next unless node.is_a?(Array) && node[0].is_a?(Symbol)

    kinds << node[0]
    node.each { |child| walk.call(child) }
  end
  Array.new(200) { |seed| walk.call(Generator.program(Random.new(seed))[:expr]) }
  missing = %i[any rescue helper array hash].reject { |kind| kinds.include?(kind) }
  raise "generator never produced #{missing.join(', ')}" unless missing.empty?

  node = [:rescue, [:bin, '+', [:lit, 1], [:var, 'a']], [:lit, 0]]
  raise 'shrinker must simplify a rescue expression' if Shrink.candidates(node).empty?

  block = [:any, [:array, [[:var, 'a']]], '<', [:lit, 1]]
  raise 'shrinker must simplify a block call' if Shrink.candidates(block).empty?

  Dir.mktmpdir('tartan-conformance-fuzz') do |dir|
    verifier = ->(_source, _declared) { 'proven' }
    report = Harness.audit(seed: 7, count: 8, verifier: verifier, ruby: DEFAULT_RUBY, dir: dir)
    raise 'expected at least one divergence' if report['divergences'].empty?

    divergence = report['divergences'].first
    raise 'a shrunk divergence must still be a string method body' unless divergence['source'].include?('def f(a, s)')

    again = Harness.audit(seed: 7, count: 8, verifier: verifier, ruby: DEFAULT_RUBY, dir: dir)
    raise 'audit is not deterministic' unless report == again

    cutoff = Harness.audit(seed: 7, count: 2, verifier: lambda { |_source, _declared|
      'cutoff'
    }, ruby: DEFAULT_RUBY, dir: dir)
    unless cutoff['agreement'].zero? && cutoff['unsupported'].positive?
      raise 'cutoff must count as unsupported, not agreement'
    end

    reasons = Harness.audit(seed: 7, count: 2, verifier: lambda { |_source, _declared|
      { 'verdict' => 'cutoff', 'reason' => 'tartan.unsupported_subtyping' }
    }, ruby: DEFAULT_RUBY, dir: dir)
    unless reasons['unsupported_reasons'] == { 'tartan.unsupported_subtyping' => 2 }
      raise 'unsupported reasons must be counted by diagnostic code'
    end

    name = Harness.write_fixture(File.join(dir, 'fixtures'), divergence)
    raise 'fixture must be named by behaviour' unless name.start_with?('proven_violates_runtime_declared_')
    raise 'fixture source missing' unless File.file?(File.join(dir, 'fixtures', "#{name}.rb"))
  end
  puts 'conformance-fuzz self-test: ok'
  0
rescue StandardError => error
  warn "conformance-fuzz self-test: #{error.message}"
  1
end

def parse_options(argv)
  options = {
    seed: 1,
    count: 8,
    ruby: DEFAULT_RUBY,
    tartan: DEFAULT_TARTAN,
    fixtures: DEFAULT_FIXTURES,
    format: 'text',
    self_test: false
  }
  parser = OptionParser.new do |opts|
    opts.banner = 'usage: check_conformance_fuzz.rb [options]'
    opts.on('--seed N', Integer, 'Random seed (default 1)') { |value| options[:seed] = value }
    opts.on('--count N', Integer, 'Programs to generate (default 8)') { |value| options[:count] = value }
    opts.on('--ruby PATH', 'Ruby binary (default ruby)') { |value| options[:ruby] = value }
    opts.on('--tartan PATH', 'tartan binary (default bin/tartan)') { |value| options[:tartan] = value }
    opts.on('--fixtures DIR', 'Where shrunk fixtures are written') { |value| options[:fixtures] = value }
    opts.on('--format FORMAT', 'text or json (default text)') { |value| options[:format] = value }
    opts.on('--self-test', 'Exercise the generator, shrinker and classifier') { options[:self_test] = true }
    opts.on('-h', '--help', 'Show this help') do
      puts opts
      exit 0
    end
  end
  parser.parse!(argv)
  options
rescue OptionParser::InvalidOption, OptionParser::MissingArgument, OptionParser::InvalidArgument => error
  warn "conformance-fuzz: #{error.message}"
  exit 2
end

if $PROGRAM_NAME == __FILE__
  begin
    options = parse_options(ARGV)
    exit self_test if options[:self_test]

    unless %w[text json].include?(options[:format])
      warn "conformance-fuzz: unknown format #{options[:format]}"
      exit 2
    end
    if options[:count] < 1 || options[:seed].negative?
      warn 'conformance-fuzz: count must be positive and seed non-negative'
      exit 2
    end

    Dir.mktmpdir('tartan-conformance-fuzz') do |dir|
      cache = {}
      verifier = lambda do |source, declared|
        cache[[source, declared]] ||= Harness.tartan_verdict(options[:tartan], source, declared, dir)
      end
      report = Harness.audit(
        seed: options[:seed], count: options[:count], verifier: verifier, ruby: options[:ruby], dir: dir
      )
      report['divergences'].each { |divergence| Harness.write_fixture(options[:fixtures], divergence) }
      output = options[:format] == 'json' ? JSON.generate(report) : Harness.text_report(report)
      puts output
      exit(report['divergences'].empty? ? 0 : 1)
    end
  rescue StandardError => error
    warn "conformance-fuzz: #{error.message}"
    exit 2
  end
end
