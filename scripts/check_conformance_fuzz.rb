#!/usr/bin/env ruby
# frozen_string_literal: true

# Fuzzes small typed Ruby programs against TARTAN and the real Ruby runtime.
#
# Each generated program is a method over primitive, collection, tuple,
# nilable or union parameters built from the arithmetic, comparison, branch
# and collection operations the bundled core contracts model, with calls
# through a helper class with several methods. The generator declares the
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
PARAM_TYPES = [
  { type: :int, declared: 'Integer' },
  { type: :string, declared: 'String' },
  { type: :array, declared: 'Array(Integer)' },
  { type: :hash, declared: 'Hash(String, Integer)' },
  { type: :tuple, declared: 'Tuple(Integer, String)' },
  { type: :nilable_int, declared: 'Integer?' },
  { type: :union, declared: 'Integer | String' }
].freeze
INPUT_POOL = {
  int: [0, 1, -1, 2, -2, 3],
  string: ['', 'a', 'xy', 'ab', 'z'],
  array: [[], [0], [1], [1, 2], [-1, 0, 2], [0, 0]],
  hash: [{}, { 'a' => 0 }, { 'a' => 1 }, { 'a' => 1, 'xy' => 2 }, { '' => -1 }],
  tuple: [[0, ''], [1, 'a'], [-1, 'xy']],
  nilable_int: [nil, 0, 1, -1, 2],
  union: [0, 1, -1, '', 'a', 'xy']
}.freeze
COMPARISONS = %w[< <= > >= == !=].freeze
BOOL_OPS = %w[& | ^].freeze
INT_METHODS = %w[abs succ pred].freeze
STRING_METHODS = %w[upcase downcase strip reverse].freeze
STRING_PREDICATES = %w[empty? include? start_with? end_with? match?].freeze
ARRAY_METHODS = %w[size empty?].freeze
HASH_METHODS = %w[size empty?].freeze
HELPER_METHODS = [
  { name: 'identity', param_type: 'Integer', return_type: 'Integer', body: 'v' },
  { name: 'increment', param_type: 'Integer', return_type: 'Integer', body: 'v + 1' },
  { name: 'double', param_type: 'Integer', return_type: 'Integer', body: 'v * 2' }
].freeze

# Generates small typed expressions and the input rows they are run on.
module Generator
  module_function

  def program(rng)
    params = pick_params(rng)
    ctx = { rng: rng, params: params }
    roll = rng.rand(10)
    if roll.zero?
      # A mixed branch is outside the emitter's rule set: the verdict is a
      # cutoff even when the runtime disagrees with the declaration.
      return {
        expr: [:if, bool_expr(ctx, 2), int_expr(ctx, 2), string_expr(ctx, 2)],
        params: params,
        declared: 'Integer'
      }
    end
    if roll == 1
      # Calls through the helper class exercise dispatch across its methods.
      return { expr: [:helper, helper_chain(rng), int_expr(ctx, 2)], params: params, declared: 'Integer' }
    end

    type = %i[int bool string][rng.rand(3)]
    declared = TYPE_NAMES.fetch(type)
    declared = (TYPE_NAMES.values - [declared]).sample(random: rng) if rng.rand(4).zero?
    { expr: expr(ctx, type, 3), params: params, declared: declared }
  end

  def pick_params(rng)
    PARAM_TYPES.sample(2, random: rng).each_with_index.map do |entry, index|
      { name: %w[x y][index], type: entry[:type], declared: entry[:declared] }
    end
  end

  def inputs(rng, params)
    Array.new(3) do
      params.to_h { |param| [param[:name], INPUT_POOL.fetch(param[:type]).sample(random: rng)] }
    end.uniq
  end

  def int_expr(ctx, depth)
    rng = ctx[:rng]
    case rng.rand(11)
    when 0 then leaf(ctx, :int)
    when 1 then [:bin, %w[+ - *].sample(random: rng), expr(ctx, :int, depth - 1), expr(ctx, :int, depth - 1)]
    when 2 then [:call, expr(ctx, :int, depth - 1), INT_METHODS.sample(random: rng), []]
    when 3 then [:call, array_expr(ctx, depth - 1), 'size', []]
    when 4 then [:call, hash_expr(ctx, depth - 1), 'size', []]
    when 5 then [:call, expr(ctx, :string, depth - 1), 'bytesize', []]
    when 6 then [:call, expr(ctx, :string, depth - 1), 'count', [expr(ctx, :string, depth - 1)]]
    when 7 then [:rescue, expr(ctx, :int, depth - 1), expr(ctx, :int, depth - 1)]
    when 8 then [:if, expr(ctx, :bool, depth - 1), expr(ctx, :int, depth - 1), expr(ctx, :int, depth - 1)]
    when 9 then narrowed_int_expr(ctx)
    else tuple_truthy_expr(ctx, :int, depth)
    end
  end

  def narrowed_int_expr(ctx)
    candidates = ctx[:params].select { |param| %i[nilable_int union].include?(param[:type]) }
    return [:lit, 0] if candidates.empty?

    param = candidates.sample(random: ctx[:rng])
    name = param[:name]
    if param[:type] == :nilable_int
      [:if, [:var, name], [:bin, '+', [:var, name], [:lit, 1]], [:lit, 0]]
    else
      [:if, [:is_a, name, 'Integer'], [:bin, '+', [:var, name], [:lit, 1]], [:lit, 0]]
    end
  end

  def bool_expr(ctx, depth)
    rng = ctx[:rng]
    case rng.rand(12)
    when 0 then [:bin, COMPARISONS.sample(random: rng), expr(ctx, :int, depth - 1), expr(ctx, :int, depth - 1)]
    when 1 then [:bin, %w[== !=].sample(random: rng), expr(ctx, :string, depth - 1), expr(ctx, :string, depth - 1)]
    when 2 then [:not, expr(ctx, :bool, depth - 1)]
    when 3 then [:bin, BOOL_OPS.sample(random: rng), expr(ctx, :bool, depth - 1), expr(ctx, :bool, depth - 1)]
    when 4 then [:call, array_expr(ctx, depth - 1), 'empty?', []]
    when 5 then [:call, array_expr(ctx, depth - 1), 'include?', [expr(ctx, :int, depth - 1)]]
    when 6 then [:call, hash_expr(ctx, depth - 1), 'key?', [expr(ctx, :string, depth - 1)]]
    when 7 then [:call, hash_expr(ctx, depth - 1), 'empty?', []]
    when 8 then [:any, array_expr(ctx, depth - 1), COMPARISONS.sample(random: rng), expr(ctx, :int, depth - 1)]
    when 9 then string_predicate(ctx, depth)
    when 10 then nil_check_expr(ctx)
    else type_test_expr(ctx)
    end
  end

  def array_expr(ctx, depth)
    rng = ctx[:rng]
    var = param_var(ctx, :array)
    return var if var && rng.rand(2).zero?

    elements = Array.new(1 + rng.rand(2)) { expr(ctx, :int, depth - 1) }
    [:array, elements]
  end

  def hash_expr(ctx, depth)
    rng = ctx[:rng]
    var = param_var(ctx, :hash)
    return var if var && rng.rand(2).zero?

    pairs = Array.new(1 + rng.rand(2)) { [expr(ctx, :string, depth - 1), expr(ctx, :int, depth - 1)] }
    [:hash, pairs]
  end

  def string_predicate(ctx, depth)
    rng = ctx[:rng]
    method = STRING_PREDICATES.sample(random: rng)
    args = method == 'empty?' ? [] : [leaf(ctx, :string)]
    [:call, expr(ctx, :string, depth - 1), method, args]
  end

  def type_test_expr(ctx)
    rng = ctx[:rng]
    candidates = ctx[:params].select { |param| %i[nilable_int union].include?(param[:type]) }
    return nil_check_expr(ctx) if candidates.empty?

    param = candidates.sample(random: rng)
    klass = param[:type] == :nilable_int ? 'Integer' : %w[Integer String].sample(random: rng)
    [:is_a, param[:name], klass]
  end

  def nil_check_expr(ctx)
    param = ctx[:params].sample(random: ctx[:rng])
    [:nil_check, param[:name]]
  end

  def string_expr(ctx, depth)
    rng = ctx[:rng]
    case rng.rand(6)
    when 0 then leaf(ctx, :string)
    when 1 then [:bin, '+', expr(ctx, :string, depth - 1), expr(ctx, :string, depth - 1)]
    when 2 then [:call, expr(ctx, :string, depth - 1), STRING_METHODS.sample(random: rng), []]
    when 3 then [:if, expr(ctx, :bool, depth - 1), expr(ctx, :string, depth - 1), expr(ctx, :string, depth - 1)]
    when 4 then narrowed_string_expr(ctx)
    else tuple_truthy_expr(ctx, :string, depth)
    end
  end

  def helper_chain(rng)
    names = HELPER_METHODS.map { |method| method[:name] }
    rng.rand(2).zero? ? [names.sample(random: rng)] : names.sample(2, random: rng)
  end

  def narrowed_string_expr(ctx)
    param = ctx[:params].find { |candidate| candidate[:type] == :union }
    return [:lit, ''] unless param

    name = param[:name]
    [:if, [:is_a, name, 'String'], [:call, [:var, name], 'upcase', []], [:lit, '']]
  end

  def tuple_truthy_expr(ctx, type, depth)
    param = ctx[:params].find { |candidate| candidate[:type] == :tuple }
    return expr(ctx, type, depth - 1) unless param

    [:if, [:var, param[:name]], expr(ctx, type, depth - 1), expr(ctx, type, depth - 1)]
  end

  def expr(ctx, type, depth)
    return leaf(ctx, type) if depth <= 0

    case type
    when :int then int_expr(ctx, depth)
    when :bool then bool_expr(ctx, depth)
    else string_expr(ctx, depth)
    end
  end

  def leaf(ctx, type)
    rng = ctx[:rng]
    case type
    when :int
      var = param_var(ctx, :int)
      return var if var && rng.rand(3).zero?

      [:lit, INPUT_POOL[:int].sample(random: rng)]
    when :bool
      [:lit, rng.rand(2).zero?]
    else
      var = param_var(ctx, :string)
      return var if var && rng.rand(3).zero?

      [:lit, INPUT_POOL[:string].sample(random: rng)]
    end
  end

  def param_var(ctx, type)
    names = ctx[:params].select { |param| param[:type] == type }.map { |param| param[:name] }
    names.empty? ? nil : [:var, names.sample(random: ctx[:rng])]
  end
end

# Renders a generated program and its declarations JSON.
module Render
  module_function

  def program(program)
    helper = helper?(program[:expr]) ? helper_source : ''
    names = program[:params].map { |param| param[:name] }.join(', ')
    "#{helper}class Generated\n  def f(#{names})\n    #{expr(program[:expr])}\n  end\nend\n"
  end

  def declarations(program)
    methods = [{
      'owner' => 'Generated',
      'method' => 'f',
      'class_method' => false,
      'params' => program[:params].map do |param|
        { 'name' => param[:name], 'type' => param[:declared], 'kind' => 'required' }
      end,
      'return_type' => program[:declared]
    }]
    if helper?(program[:expr])
      HELPER_METHODS.each do |method|
        methods << {
          'owner' => 'Helper',
          'method' => method[:name],
          'class_method' => false,
          'params' => [{ 'name' => 'v', 'type' => method[:param_type], 'kind' => 'required' }],
          'return_type' => method[:return_type]
        }
      end
    end
    JSON.generate({
                    'schema_version' => 1,
                    'source' => 'conformance-fuzz',
                    'source_version' => 'tartan',
                    'methods' => methods
                  })
  end

  def helper?(node)
    return false unless node.is_a?(Array)

    node[0] == :helper || node.any? { |child| child.is_a?(Array) && helper?(child) }
  end

  def helper_source
    methods = HELPER_METHODS.map do |method|
      "  def #{method[:name]}(v)\n    #{method[:body]}\n  end\n"
    end.join("\n")
    "class Helper\n#{methods}end\n\n"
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
    when :any then "#{expr(node[1])}.any? { |item| item #{node[2]} #{expr(node[3])} }"
    when :rescue
      "(begin\n#{expr(node[1])}\nrescue StandardError\n#{expr(node[2])}\nend)"
    when :nil_check then "#{node[1]}.nil?"
    when :is_a then "#{node[1]}.is_a?(#{node[2]})"
    when :helper
      node[1].reverse.reduce(expr(node[2])) { |inner, method| "Helper.new.#{method}(#{inner})" }
    else raise "unknown node #{node[0]}"
    end
  end

  def literal(value)
    value.is_a?(String) ? value.inspect : value.to_s
  end
end

# Minimises an expression and its inputs while a predicate still holds.
module Shrink
  module_function

  def child_variants(node, types)
    result = []
    case node[0]
    when :bin
      candidates(node[2], types).each { |child| result << [:bin, node[1], child, node[3]] }
      candidates(node[3], types).each { |child| result << [:bin, node[1], node[2], child] }
    when :call
      candidates(node[1], types).each { |child| result << [:call, child, node[2], node[3]] }
      node[3].each_with_index do |argument, index|
        candidates(argument, types).each do |child|
          copy = node[3].dup
          copy[index] = child
          result << [:call, node[1], node[2], copy]
        end
      end
    when :any
      candidates(node[1], types).each { |child| result << [:any, child, node[2], node[3]] }
      candidates(node[3], types).each { |child| result << [:any, node[1], node[2], child] }
    when :rescue
      candidates(node[1], types).each { |child| result << [:rescue, child, node[2]] }
      candidates(node[2], types).each { |child| result << [:rescue, node[1], child] }
    when :helper
      candidates(node[2], types).each { |child| result << [:helper, node[1], child] }
      result << [:helper, [node[1].first], node[2]] if node[1].size > 1
    when :if
      result << [:if, [:lit, true], node[2], node[3]]
      result << [:if, [:lit, false], node[2], node[3]]
      candidates(node[1], types).each { |child| result << [:if, child, node[2], node[3]] }
      candidates(node[2], types).each { |child| result << [:if, node[1], child, node[3]] }
      candidates(node[3], types).each { |child| result << [:if, node[1], node[2], child] }
    when :not
      candidates(node[1], types).each { |child| result << [:not, child] }
    when :array
      node[1].each_with_index do |element, index|
        candidates(element, types).each do |child|
          copy = node[1].dup
          copy[index] = child
          result << [:array, copy]
        end
      end
    when :hash
      node[1].each_with_index do |(key, value), index|
        candidates(key, types).each do |child|
          copy = node[1].dup
          copy[index] = [child, value]
          result << [:hash, copy]
        end
        candidates(value, types).each do |child|
          copy = node[1].dup
          copy[index] = [key, child]
          result << [:hash, copy]
        end
      end
    end
    result
  end

  def both(spec, rows, &)
    types = types_of(spec)
    spec = program(spec, types, rows, &)
    rows = inputs(spec, rows, &)
    [spec, rows]
  end

  def types_of(spec)
    spec[:params].to_h { |param| [param[:name], param[:type]] }
  end

  def program(spec, types, rows, &reproduces)
    loop do
      smaller = candidates(spec[:expr], types).find do |expr|
        reproduces.call(spec.merge(expr: expr), rows)
      end
      break unless smaller

      spec = spec.merge(expr: smaller)
    end
    spec
  end

  # Strictly smaller expressions of the same type, in a fixed order.
  def candidates(node, types)
    return [] if node[0] == :lit

    result = [literal_for(expr_type(node, types))]
    result.concat(children(node, types))
    result.concat(child_variants(node, types))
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

  def children(node, types)
    case node[0]
    when :bin
      [node[2], node[3]].select { |child| expr_type(child, types) == expr_type(node, types) }
    when :if then [node[2], node[3]]
    when :rescue then [node[1], node[2]]
    when :helper then [node[2]]
    else []
    end
  end

  def expr_type(node, types)
    case node[0]
    when :lit then if node[1].is_a?(String)
                     :string
                   else
                     (node[1].is_a?(Integer) ? :int : :bool)
                   end
    when :var then types.fetch(node[1])
    when :not, :any, :nil_check, :is_a then :bool
    when :bin then bin_type(node, types)
    when :call then call_type(node[2])
    when :if then expr_type(node[2], types)
    when :array then :array
    when :hash then :hash
    when :rescue, :helper then expr_type(node[0] == :rescue ? node[1] : node[2], types)
    end
  end

  def bin_type(node, types)
    return :bool if (COMPARISONS + BOOL_OPS).include?(node[1])
    return :string if node[1] == '+' && [node[2], node[3]].any? { |child| expr_type(child, types) == :string }

    :int
  end

  def call_type(method)
    return :int if %w[size bytesize count abs succ pred].include?(method)
    return :string if STRING_METHODS.include?(method)

    :bool
  end

  def inputs(spec, rows, &reproduces)
    pools = pools_for(spec)
    loop do
      changed = false
      rows.each_index do |index|
        smaller = smaller_inputs(rows[index], pools).find do |row|
          trial = rows.dup
          trial[index] = row
          reproduces.call(spec, trial)
        end
        next unless smaller

        rows = rows.dup
        rows[index] = smaller
        changed = true
      end
      if rows.size > 1 && reproduces.call(spec, rows[0..-2])
        rows = rows[0..-2]
        changed = true
      end
      break unless changed
    end
    rows
  end

  def pools_for(spec)
    spec[:params].to_h { |param| [param[:name], INPUT_POOL.fetch(param[:type])] }
  end

  def smaller_inputs(row, pools)
    result = []
    pools.each do |name, pool|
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
      value = Generated.new.f(row['x'], row['y'])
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

  VERDICT_PRIORITY = %w[error cutoff conditional refuted proven].freeze

  def tartan_verdict(tartan, source, declarations, dir)
    path = File.join(dir, 'program.rb')
    declarations_path = File.join(dir, 'declarations.json')
    File.write(path, source)
    File.write(declarations_path, declarations)
    stdout, stderr, _status = Open3.capture3(
      tartan, 'verify', path, '--declarations', declarations_path, '--format', 'json', chdir: ROOT
    )
    verdict_from(stdout, stderr)
  rescue StandardError
    'error'
  end

  def verdict_from(stdout, stderr)
    reports = parse_reports(stdout)
    cutoffs = cutoff_reasons(stderr)
    verdicts = reports.map { |report| report['verdict'].to_s }
    verdicts << 'cutoff' unless cutoffs.empty?
    { 'verdict' => overall_verdict(verdicts), 'reasons' => unsupported_reasons(reports, cutoffs) }
  end

  def parse_reports(stdout)
    parsed = stdout.lines.filter_map do |line|
      JSON.parse(line)
    rescue JSON::ParserError
      nil
    end
    parsed.select { |report| report.is_a?(Hash) && report['verdict'] }
  end

  def cutoff_reasons(stderr)
    stderr.lines.filter_map do |line|
      match = /\Atartan verify: (cutoff\.[a-z_]+):/.match(line)
      match && match[1]
    end
  end

  def overall_verdict(verdicts)
    return 'error' if verdicts.empty?

    VERDICT_PRIORITY.find { |token| verdicts.include?(token) } || verdicts.first
  end

  def unsupported_reasons(reports, cutoffs)
    reasons = cutoffs.dup
    reports.each do |report|
      verdict = report['verdict'].to_s
      next if %w[proven refuted].include?(verdict)

      diagnostics = report['diagnostics']
      codes = if diagnostics.is_a?(Array)
                diagnostics.filter_map do |diagnostic|
                  diagnostic['code'] if diagnostic.is_a?(Hash)
                end
              else
                []
              end
      reason_codes = codes.empty? ? [verdict] : codes
      reasons.concat(reason_codes)
    end
    reasons.uniq.sort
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
      rows = Generator.inputs(rng, program[:params])
      source = Render.program(program)
      declarations = Render.declarations(program)
      verdict = cache[[source, declarations]] ||= verifier.call(source, declarations)
      token = verdict_of(verdict)
      verdicts[token] += 1
      results = runtime(ruby, source, rows, dir)
      outcome = classify(token, results, program[:declared])
      case outcome
      when :agreement then agreement += 1
      when :unsupported
        unsupported += 1
        reason_of(verdict).each { |reason| unsupported_reasons[reason] += 1 }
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
      verdict = verifier.call(source, Render.declarations(candidate))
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
      'inputs' => inputs,
      'declarations' => JSON.parse(Render.declarations(minimum))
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
    reasons = value.is_a?(Hash) ? (value['reasons'] || value['reason'] || value['verdict']) : value
    list = Array(reasons).compact.map(&:to_s).reject(&:empty?)
    list.empty? ? ['unclassified'] : list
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
      'declarations' => divergence['declarations']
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

  programs = Array.new(200) { |seed| Generator.program(Random.new(seed)) }
  kinds = []
  helper_methods = []
  walk = lambda do |node|
    next unless node.is_a?(Array) && node[0].is_a?(Symbol)

    kinds << node[0]
    helper_methods << node[1] if node[0] == :helper
    node.each { |child| walk.call(child) }
  end
  programs.each { |program| walk.call(program[:expr]) }
  missing = %i[any rescue helper array hash nil_check is_a].reject { |kind| kinds.include?(kind) }
  raise "generator never produced #{missing.join(', ')}" unless missing.empty?

  expected_helper_methods = HELPER_METHODS.map { |method| method[:name] }.sort
  used_helper_methods = helper_methods.flatten.uniq.sort
  unused_helper_methods = expected_helper_methods - used_helper_methods
  unless unused_helper_methods.empty?
    raise "generator never exercised helper methods #{unused_helper_methods.join(', ')}"
  end
  raise 'no helper expression chains multiple helper methods' unless helper_methods.any? { |methods| methods.size > 1 }

  param_types = programs.flat_map { |program| program[:params].map { |param| param[:type] } }.uniq
  missing_types = PARAM_TYPES.map { |entry| entry[:type] } - param_types
  raise "generator never used parameter types #{missing_types.join(', ')}" unless missing_types.empty?

  declared_params = programs.flat_map do |program|
    JSON.parse(Render.declarations(program))['methods'].first['params'].map { |param| param['type'] }
  end.uniq
  missing_declared = PARAM_TYPES.map { |entry| entry[:declared] } - declared_params
  raise "declarations never named #{missing_declared.join(', ')}" unless missing_declared.empty?

  unless programs.all? { |program| program[:params].map { |param| param[:name] } == %w[x y] }
    raise 'generated parameters must be named x and y'
  end

  helper_program = programs.find { |program| Render.helper?(program[:expr]) }
  helper_source = Render.program(helper_program)
  expected_helper_methods.each do |name|
    raise "helper class must define #{name}" unless helper_source.include?("def #{name}(v)")
  end
  helper_declared = JSON.parse(Render.declarations(helper_program))['methods']
                        .select { |method| method['owner'] == 'Helper' }
                        .map { |method| method['method'] }.sort
  raise 'declarations must cover every helper method' unless helper_declared == expected_helper_methods

  observed_values = Hash.new { |hash, key| hash[key] = [] }
  programs.each_with_index do |program, index|
    rows = Generator.inputs(Random.new(1000 + index), program[:params])
    raise 'inputs must be deterministic' unless rows == Generator.inputs(Random.new(1000 + index), program[:params])

    program[:params].each { |param| observed_values[param[:type]].concat(rows.map { |row| row[param[:name]] }) }
  end
  INPUT_POOL.each_key do |type|
    raise "input pool for #{type} was never sampled" if observed_values[type].empty?
  end
  if observed_values[:nilable_int].none?(&:nil?) || observed_values[:array].uniq.size < 2
    raise 'input pool did not expand'
  end

  types = { 'x' => :int, 'y' => :union }
  node = [:rescue, [:bin, '+', [:lit, 1], [:var, 'x']], [:lit, 0]]
  raise 'shrinker must simplify a rescue expression' if Shrink.candidates(node, types).empty?

  block = [:any, [:array, [[:var, 'x']]], '<', [:lit, 1]]
  raise 'shrinker must simplify a block call' if Shrink.candidates(block, types).empty?

  hash = [:hash, [[[:lit, 'a'], [:bin, '+', [:var, 'x'], [:lit, 1]]]]]
  hash_candidates = Shrink.candidates(hash, types)
  raise 'shrinker must simplify inside hash pairs' unless hash_candidates.include?([:hash, [[[:lit, 'a'], [:lit, 0]]]])

  raise 'shrinker must simplify a nil check' unless Shrink.candidates([:nil_check, 'x'], types).include?([:lit, false])
  raise 'shrinker must simplify an is_a test' unless Shrink.candidates([:is_a, 'y', 'Integer'],
                                                                       types).include?([:lit, false])

  helper_node = [:helper, %w[identity double], [:var, 'x']]
  unless Shrink.candidates(helper_node, types).include?([:helper, ['identity'], [:var, 'x']])
    raise 'shrinker must drop helper chain methods'
  end

  pools = { 'x' => INPUT_POOL[:array], 'y' => INPUT_POOL[:nilable_int] }
  smaller = Shrink.smaller_inputs({ 'x' => [1, 2], 'y' => 0 }, pools)
  unless smaller.any? { |row| row['x'] == [] } && smaller.any? { |row| row['y'].nil? }
    raise 'shrinker must offer simpler collection and nilable inputs'
  end

  proven = JSON.generate({ 'verdict' => 'proven', 'diagnostics' => [] })
  refuted = JSON.generate({ 'verdict' => 'refuted', 'diagnostics' => [{ 'code' => 'tartan.refuted_obligation' }] })
  cutoff = JSON.generate({
                           'verdict' => 'cutoff',
                           'diagnostics' => [{ 'code' => 'tartan.search_limit_exceeded' },
                                             { 'code' => 'tartan.toolchain_error' }]
                         })
  collected = Harness.verdict_from("#{proven}\n#{cutoff}\n",
                                   "tartan verify: cutoff.unsupported_syntax: Generated#f: nope\n")
  expected_reasons = %w[cutoff.unsupported_syntax tartan.search_limit_exceeded tartan.toolchain_error]
  unless collected['verdict'] == 'cutoff' && collected['reasons'] == expected_reasons
    raise "all unsupported diagnostics must be collected: #{collected.inspect}"
  end
  raise 'refutation must outrank a proof' unless Harness.verdict_from("#{proven}\n#{refuted}\n",
                                                                      '')['verdict'] == 'refuted'
  raise 'an empty run must be an error' unless Harness.verdict_from('', '')['verdict'] == 'error'

  Dir.mktmpdir('tartan-conformance-fuzz') do |dir|
    verifier = ->(_source, _declarations) { 'proven' }
    report = Harness.audit(seed: 7, count: 8, verifier: verifier, ruby: DEFAULT_RUBY, dir: dir)
    raise 'expected at least one divergence' if report['divergences'].empty?

    divergence = report['divergences'].first
    raise 'a shrunk divergence must still be a string method body' unless divergence['source'].include?('def f(x, y)')

    again = Harness.audit(seed: 7, count: 8, verifier: verifier, ruby: DEFAULT_RUBY, dir: dir)
    raise 'audit is not deterministic' unless report == again

    cutoff_verdict = Harness.audit(seed: 7, count: 2, verifier: lambda { |_source, _declarations|
      'cutoff'
    }, ruby: DEFAULT_RUBY, dir: dir)
    unless cutoff_verdict['agreement'].zero? && cutoff_verdict['unsupported'].positive?
      raise 'cutoff must count as unsupported, not agreement'
    end

    reasons = Harness.audit(seed: 7, count: 2, verifier: lambda { |_source, _declarations|
      { 'verdict' => 'cutoff', 'reasons' => %w[tartan.unsupported_subtyping tartan.toolchain_error] }
    }, ruby: DEFAULT_RUBY, dir: dir)
    expected = { 'tartan.toolchain_error' => 2, 'tartan.unsupported_subtyping' => 2 }
    raise 'every unsupported reason must be counted' unless reasons['unsupported_reasons'] == expected

    name = Harness.write_fixture(File.join(dir, 'fixtures'), divergence)
    raise 'fixture must be named by behaviour' unless name.start_with?('proven_violates_runtime_declared_')
    raise 'fixture source missing' unless File.file?(File.join(dir, 'fixtures', "#{name}.rb"))

    metadata = JSON.parse(File.read(File.join(dir, 'fixtures', "#{name}.json")))
    unless metadata['declarations']['methods'].any? { |method| method['method'] == 'f' }
      raise 'fixture metadata must carry the declarations'
    end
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
      verifier = lambda do |source, declarations|
        cache[[source, declarations]] ||= Harness.tartan_verdict(options[:tartan], source, declarations, dir)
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
