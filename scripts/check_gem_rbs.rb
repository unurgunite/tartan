#!/usr/bin/env ruby
# frozen_string_literal: true

# Runs a Ruby command under TracePoint and checks the classes of arguments and
# return values against external gem RBS declarations.  A violated signature
# is reported with its actual and expected class so it can be marked rejected
# and excluded from later proofs.
#
# Exit codes: 0 no violations, 1 violation, 2 setup or option error.

require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

# Conformance harness for external gem RBS declarations.
module GemRbsCheck
  MISSING = Object.new

  # Run inside the observed child process, collecting classes against the
  # declarations document named by TARTAN_GEM_RBS_DECLARATIONS.
  def self.run_child
    out = ENV.fetch('TARTAN_GEM_RBS_OUT', nil)
    declarations = JSON.parse(File.read(ENV.fetch('TARTAN_GEM_RBS_DECLARATIONS', '')))
    rejected = Array(declarations['rejected'])
    @signatures = {}
    Array(declarations['methods']).each do |entry|
      symbol = entry_symbol(entry)
      next if rejected.include?(symbol)

      @signatures[symbol] = entry
    end
    @observations = {}
    @violations = []
    install_trace
    at_exit do
      write_child_output(out)
    end
  end

  def self.entry_symbol(entry)
    owner = entry['owner'].to_s
    entry['class_method'] ? "#{owner}.#{entry['method']}" : "#{owner}##{entry['method']}"
  end

  def self.install_trace
    trace = TracePoint.new(:call, :return) do |trace_point|
      symbol = trace_symbol(trace_point)
      signature = symbol && @signatures[symbol]
      next unless signature

      handle_event(trace_point, symbol, signature)
    end
    trace.enable
  end

  def self.handle_event(trace_point, symbol, signature)
    slot = (@observations[symbol] ||= { 'calls' => 0, 'violations' => [], 'classes' => [], 'values' => [] })
    if trace_point.event == :call
      slot['calls'] += 1
      check_params(symbol, signature, trace_point)
    else
      check_value(symbol, 'return', nil, trace_point.return_value, signature['return_type'])
    end
  end

  def self.write_child_output(out)
    return unless out

    File.write(out, JSON.generate('observations' => @observations, 'violations' => @violations))
  rescue StandardError
    nil
  end

  def self.trace_symbol(trace_point)
    owner = trace_owner(trace_point)
    return nil if owner.nil? || owner.empty?

    defined = trace_point.defined_class
    class_method = defined.respond_to?(:singleton_class?) && defined.singleton_class?
    class_method ? "#{owner}.#{trace_point.method_id}" : "#{owner}##{trace_point.method_id}"
  rescue StandardError
    nil
  end

  def self.trace_owner(trace_point)
    defined = trace_point.defined_class
    if defined.respond_to?(:singleton_class?) && defined.singleton_class?
      attached = defined.respond_to?(:attached_object) ? defined.attached_object : nil
      return attached.name if attached.respond_to?(:name) && attached.name
    end
    name = defined.name
    return name if name && !name.start_with?('#<')

    trace_point.self.is_a?(Module) ? trace_point.self.name : trace_point.self.class.name
  rescue StandardError
    nil
  end

  def self.check_params(symbol, signature, trace_point)
    declared = Array(signature['params'])
    trace_point.parameters.each_with_index do |(kind, name), index|
      next if name.nil? || kind == :block

      value = binding_value(trace_point, name)
      next if value.equal?(MISSING)

      decl = declared[index] || declared.find { |param| param['name'] == name.to_s }
      next unless decl

      check_param_value(symbol, decl, kind, value)
    end
  end

  # A positional parameter is checked as one value, so an Array or Hash is
  # compared with the declared collection type.  A rest parameter binds the
  # argument list itself, so its declared type describes each element.
  def self.check_param_value(symbol, decl, kind, value)
    text = decl['type'].to_s
    return check_value(symbol, 'parameter', decl['name'], value, text) if whole_collection?(kind, text)
    return check_value(symbol, 'parameter', decl['name'], value, text) unless %i[rest keyrest].include?(kind)

    values = if value.is_a?(Array)
               value
             elsif value.is_a?(Hash)
               value.values
             else
               [value]
             end
    values.each { |item| check_value(symbol, 'parameter', decl['name'], item, text) }
  end

  def self.whole_collection?(kind, text)
    (kind == :rest && text.start_with?('Array')) || (kind == :keyrest && text.start_with?('Hash'))
  end

  def self.binding_value(trace_point, name)
    trace_point.binding.local_variable_get(name)
  rescue StandardError
    MISSING
  end

  def self.check_value(symbol, kind, param, value, text)
    expected = parse_type(text)
    slot = (@observations[symbol] ||= { 'calls' => 0, 'violations' => [], 'classes' => [], 'values' => [] })
    record_observed_value(slot, value)
    return if matches?(value, expected)

    actual = value.class.name || 'anonymous'
    violation = {
      'symbol' => symbol, 'kind' => kind, 'param' => param,
      'actual' => actual, 'expected' => text.to_s
    }
    @violations << violation
    slot['violations'] << violation
  end

  def self.record_observed_value(slot, value)
    name = value.class.name || 'anonymous'
    slot['classes'] << name unless slot['classes'].include?(name)
    rendered = render_value(value)
    return if slot['values'].size >= 5 || slot['values'].include?(rendered)

    slot['values'] << rendered
  end

  def self.render_value(value)
    case value
    when nil, true, false, Numeric, String, Symbol then value.inspect
    when Array then "Array(#{value.size})"
    when Hash then "Hash(#{value.size})"
    else value.class.name || 'anonymous'
    end
  end

  def self.parse_type(text)
    text = text.to_s.strip
    parts = split_top(text, '|')
    return { 'kind' => 'union', 'members' => parts.map { |part| parse_type(part) } } if parts.size > 1
    return nilable_type(text) if text.end_with?('?')

    primitives = {
      'Integer' => 'int', 'Int' => 'int', 'Float' => 'float', 'String' => 'string',
      'Bool' => 'bool', 'bool' => 'bool', 'Boolean' => 'bool', 'Symbol' => 'symbol',
      'nil' => 'nil', 'Nil' => 'nil', 'bot' => 'bot', 'Bot' => 'bot'
    }
    return { 'kind' => 'top' } if %w[untyped void top Top].include?(text)
    return { 'kind' => 'prim', 'name' => primitives[text] } if primitives.key?(text)
    return tuple_type(text) if text.start_with?('Tuple(') && text.end_with?(')')

    if (open = text.index('(')) && text.end_with?(')')
      args = split_top(text[(open + 1)..-2].to_s, ',').map { |part| parse_type(part) }
      return { 'kind' => 'nominal', 'name' => text[0...open], 'args' => args }
    end
    { 'kind' => 'nominal', 'name' => text, 'args' => [] }
  end

  def self.nilable_type(text)
    inner = parse_type(text[0...-1])
    return inner if inner['kind'] == 'top'

    { 'kind' => 'union', 'members' => [inner, { 'kind' => 'prim', 'name' => 'nil' }] }
  end

  def self.tuple_type(text)
    inner = text[6..-2].to_s
    elems = inner.empty? ? [] : split_top(inner, ',').map { |part| parse_type(part) }
    { 'kind' => 'tuple', 'elems' => elems }
  end

  def self.split_top(text, separator)
    parts = []
    depth = 0
    current = +''
    text.each_char do |char|
      depth += 1 if char == '('
      depth -= 1 if char == ')'
      if char == separator && depth.zero?
        parts << current.strip
        current = +''
      else
        current << char
      end
    end
    parts << current.strip
    parts
  end

  def self.matches?(value, type)
    case type['kind']
    when 'top' then true
    when 'bot' then false
    when 'union' then type['members'].any? { |member| matches?(value, member) }
    when 'tuple' then value.is_a?(Array) && value.size == type['elems'].size
    when 'prim' then primitive_matches?(value, type['name'])
    when 'nominal' then nominal_matches?(value, type)
    end
  rescue StandardError
    false
  end

  def self.primitive_matches?(value, name)
    case name
    when 'int' then value.is_a?(Integer)
    when 'float' then value.is_a?(Float)
    when 'string' then value.is_a?(String)
    when 'bool' then value.is_a?(TrueClass) || value.is_a?(FalseClass)
    when 'symbol' then value.is_a?(Symbol)
    when 'nil' then value.nil?
    else false
    end
  end

  def self.nominal_matches?(value, type)
    name = type['name']
    args = type['args'] || []
    return array_matches?(value, args[0]) if name == 'Array'
    return hash_matches?(value, args) if name == 'Hash'
    return value.is_a?(Range) if name == 'Range'
    return value.is_a?(TrueClass) || value.is_a?(FalseClass) if name == 'Boolean'

    value.class.ancestors.any? { |ancestor| ancestor.name == name }
  end

  # An element type that is untyped (an RBS type variable or a declared top)
  # says nothing about the elements, so only the collection class is checked.
  def self.array_matches?(value, element)
    return false unless value.is_a?(Array)
    return true if element.nil? || element['kind'] == 'top'

    value.all? { |item| matches?(item, element) }
  end

  def self.hash_matches?(value, args)
    return false unless value.is_a?(Hash)

    key_type = args[0]
    value_type = args[1]
    return true if key_type.nil? && value_type.nil?
    return true if key_type && key_type['kind'] == 'top' && value_type && value_type['kind'] == 'top'

    check_key = key_type && key_type['kind'] != 'top'
    check_value = value_type && value_type['kind'] != 'top'
    value.all? do |key, item|
      (!check_key || matches?(key, key_type)) && (!check_value || matches?(item, value_type))
    end
  end

  # The child process branch runs before any CLI option handling.
  def self.cli(argv)
    options, error = parse_args(argv)
    return error if error

    return self_test if options[:self_test]
    return usage if options[:help]

    run_check(options)
  rescue StandardError => error
    warn "gem-rbs: #{error.message}"
    2
  end

  def self.parse_args(argv)
    options = { update: false, json: false, self_test: false, help: false, command: [] }
    index = 0
    while index < argv.size
      arg = argv[index]
      break if arg == '--'

      case arg
      when '--declarations'
        index += 1
        options[:declarations] = argv[index]
      when '--update-declarations' then options[:update] = true
      when '--json' then options[:json] = true
      when '--self-test' then options[:self_test] = true
      when '-h', '--help' then options[:help] = true
      else
        return [options, "unknown option #{arg}"]
      end
      index += 1
    end
    options[:command] = argv[(index + 1)..] || []
    [options, nil]
  end

  def self.self_test
    bin = ENV['TARTAN_BIN'] || File.expand_path('../bin/tartan', __dir__)
    return missing_binary(bin) unless File.executable?(bin)

    Dir.mktmpdir('tartan-gem-rbs-self-test') do |dir|
      declarations = File.join(dir, 'declarations.json')
      write_self_test_fixture(dir)
      unless convert_fixture?(bin, dir, declarations)
        warn 'gem-rbs self-test: could not convert fixture declarations'
        return 2
      end
      first = run_check(
        declarations: declarations, update: true, json: true, self_test: false, help: false,
        command: [RbConfig.ruby, File.join(dir, 'driver.rb')]
      )
      document = JSON.parse(File.read(declarations))
      rejected = Array(document['rejected'])
      second = run_check(
        declarations: declarations, update: false, json: true, self_test: false, help: false,
        command: [RbConfig.ruby, File.join(dir, 'driver.rb')]
      )
      unless first == 1 && rejected.include?('GemCalc#echo') &&
             rejected.include?('GemCalc#names') && second.zero?
        warn "gem-rbs self-test failed: first=#{first} rejected=#{rejected.inspect} second=#{second}"
        return 1
      end
      puts 'gem-rbs self-test: wrong gem signature caught and rejected'
      0
    end
  end

  def self.run_check(options)
    return usage unless options[:declarations] && !options[:command].empty?

    document = JSON.parse(File.read(options[:declarations]))
    external = document['external']
    raise 'declarations have no external gem provenance' unless external.is_a?(Hash)

    Dir.mktmpdir('tartan-gem-rbs') do |dir|
      out = File.join(dir, 'observations.json')
      env = child_env(options[:declarations], out)
      stdout, stderr, status = Open3.capture3(env, *options[:command])
      print stdout unless stdout.empty?
      warn stderr unless stderr.empty?
      data = File.file?(out) ? JSON.parse(File.read(out)) : { 'observations' => {}, 'violations' => [] }
      violations = Array(data['violations'])
      print_report(external, data, violations, options[:json])
      apply_rejections(options[:declarations], document, violations) if options[:update] && !violations.empty?
      return 1 unless violations.empty?
      return 2 unless status.success?

      0
    end
  end

  def self.usage
    warn 'usage: ruby scripts/check_gem_rbs.rb --declarations PATH [--json] [--update-declarations] -- COMMAND...'
    2
  end

  def self.child_env(declarations, out)
    script = File.expand_path(__FILE__)
    rubyopt = ENV.fetch('RUBYOPT', nil)
    preload = "-r#{script}"
    {
      'RUBYOPT' => rubyopt && !rubyopt.empty? ? "#{rubyopt} #{preload}" : preload,
      'TARTAN_GEM_RBS_CHILD' => '1',
      'TARTAN_GEM_RBS_DECLARATIONS' => File.expand_path(declarations),
      'TARTAN_GEM_RBS_OUT' => out
    }
  end

  def self.print_report(external, data, violations, json)
    summary = {
      'gem' => external['gem'], 'version' => external['version'], 'digest' => external['digest'],
      'files' => Array(external['files']).map { |file| file['path'] },
      'observations' => data['observations'].size, 'violations' => violations.size
    }
    if json
      puts JSON.generate(summary.merge('details' => violations, 'observed' => data['observations']))
      return
    end
    puts "gem-rbs: gem=#{external['gem']} version=#{external['version']} digest=#{external['digest']} " \
         "files=#{summary['files'].join(',')} calls=#{data['observations'].size} violations=#{violations.size}"
    violations.each do |violation|
      location = violation['param'] ? " param=#{violation['param']}" : ''
      warn "gem-rbs: violated #{violation['symbol']} #{violation['kind']}#{location}: " \
           "#{violation['actual']} is not #{violation['expected']}"
    end
  end

  def self.apply_rejections(path, document, violations)
    rejected = Array(document['rejected'])
    violations.each { |violation| rejected << violation['symbol'] }
    document['rejected'] = rejected.uniq.sort
    File.write(path, "#{JSON.pretty_generate(document)}\n")
    puts "gem-rbs: rejected #{document['rejected'].join(',')} in #{path}"
  end

  def self.missing_binary(bin)
    warn "gem-rbs self-test: no tartan binary at #{bin}"
    2
  end

  def self.write_self_test_fixture(dir)
    Dir.mkdir(File.join(dir, 'sig'))
    Dir.mkdir(File.join(dir, 'lib'))
    File.write(File.join(dir, 'sig', 'calc.rbs'), <<~RBS)
      class GemCalc
        def echo: (Integer x) -> String
        def add: (Integer a, Integer b) -> Integer
        def names: (Array[String] items) -> Array[String]
      end
    RBS
    File.write(File.join(dir, 'lib', 'calc.rb'), <<~RUBY)
      class GemCalc
        def echo(x)
          x
        end

        def add(a, b)
          a + b
        end

        def names(items)
          items
        end
      end
    RUBY
    File.write(File.join(dir, 'driver.rb'), <<~RUBY)
      require #{File.join(dir, 'lib', 'calc').inspect}
      calc = GemCalc.new
      calc.echo(1)
      calc.add(1, 2)
      calc.names([1])
    RUBY
  end

  def self.convert_fixture?(bin, dir, declarations)
    _stdout, _stderr, status = Open3.capture3(
      bin, 'declarations', '--gem', 'gemcalc', '--gem-version', '0.1.0',
      '-o', declarations, File.join(dir, 'sig')
    )
    status.success?
  end
end

if ENV['TARTAN_GEM_RBS_CHILD'] == '1'
  GemRbsCheck.run_child
else
  exit GemRbsCheck.cli(ARGV)
end
