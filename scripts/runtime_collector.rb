# frozen_string_literal: true

# Loaded into a Ruby test process by `tartan runtime` through RUBYOPT.
# Records method calls and return classes for paths under the requested
# prefixes, samples Array/Hash elements to a bounded depth, and enforces
# declared parameter and return classes when TARTAN_RUNTIME_ENFORCE is set.
require 'json'

# Runtime collector module loaded by `tartan runtime`.
module TartanRuntime
  MISSING = Object.new
  COLLECTOR = File.expand_path(__FILE__)
  OUT = ENV.fetch('TARTAN_RUNTIME_OUT', nil)
  PATHS = ENV.fetch('TARTAN_RUNTIME_PATHS', '').split(File::PATH_SEPARATOR).reject(&:empty?).map do |p|
    File.realpath(p)
  rescue StandardError
    File.expand_path(p)
  end
  DECLARATIONS = ENV.fetch('TARTAN_RUNTIME_DECLARATIONS', nil)
  ENFORCE = ENV.fetch('TARTAN_RUNTIME_ENFORCE', nil)
  FAIL_FAST = ENV['TARTAN_RUNTIME_FAIL_FAST'] == '1'
  C_CALLS = ENV['TARTAN_RUNTIME_C_CALLS'] == '1'
  SAMPLES = [ENV.fetch('TARTAN_RUNTIME_SAMPLES', '5').to_i, 1].max
  DEPTH = [ENV.fetch('TARTAN_RUNTIME_DEPTH', '2').to_i, 0].max
  MAX_CONTAINERS = 20

  class Violation < StandardError; end

  @observations = {}
  @violations = []
  @c_calls = {}
  @raised = {}

  def self.load_declarations
    return {} unless DECLARATIONS && File.file?(DECLARATIONS)

    document = JSON.parse(File.read(DECLARATIONS))
    Array(document['methods']).each_with_object({}) do |entry, index|
      owner = entry['owner'].to_s
      key = entry['class_method'] ? "#{owner}.#{entry['method']}" : "#{owner}##{entry['method']}"
      index[key] = entry
    end
  rescue StandardError
    {}
  end

  @declarations = load_declarations

  def self.record(trace, event)
    path = trace.path
    return unless under_paths?(path)

    symbol = symbol_for(trace)
    return unless symbol

    key = symbol
    entry = (@observations[key] ||= {
      'file' => relative(path), 'line' => trace.lineno, 'calls' => 0,
      'params' => {}, 'returns' => { 'classes' => {}, 'containers' => [] }
    })
    if event == :call
      entry['calls'] += 1
      observe_params(entry, trace, symbol)
    else
      observe_return(entry, trace, symbol)
    end
  end

  # An exception exit fires :return with a nil value; the :raise and :rescue
  # events tell it apart from a method that really returned nil.
  def self.record_raise(trace)
    @raised[Thread.current] = trace.raised_exception
  end

  def self.record_rescue(trace)
    # Only the frame that catches the exception clears it; nested rescues
    # inside a library call must not hide the unwind of outer frames.
    raised = @raised[Thread.current]
    return if raised.nil? || !trace.raised_exception.equal?(raised)

    @raised.delete(Thread.current)
  end

  def self.record_c_call(trace)
    return unless under_paths?(trace.path)

    klass = trace.defined_class
    name = klass.respond_to?(:name) && klass.name ? klass.name : klass.to_s
    key = "#{name}##{trace.method_id}"
    @c_calls[key] = @c_calls.fetch(key, 0) + 1
  end

  def self.under_paths?(path)
    return false if path.nil? || path.empty? || path == COLLECTOR

    expanded = begin
      File.realpath(path)
    rescue StandardError
      File.expand_path(path)
    end
    PATHS.empty? || PATHS.any? { |prefix| expanded == prefix || expanded.start_with?("#{prefix}/") }
  end

  def self.symbol_for(trace)
    owner = owner_for(trace)
    return nil if owner.nil? || owner.empty?

    defined = trace.defined_class
    class_method = defined.respond_to?(:singleton_class?) && defined.singleton_class?
    symbol = class_method ? "#{owner}.#{trace.method_id}" : "#{owner}##{trace.method_id}"
    # The same Ruby class can be reopened or monkeypatched; the collector uses
    # the canonical owner/method spelling the declarations document uses.
    declared = @declarations.keys.find do |key|
      key.split('#').first.split('.').first == owner && key.split(/[#.]/, 2).last == trace.method_id.to_s
    end
    declared || symbol
  end

  def self.owner_for(trace)
    defined = trace.defined_class
    if defined.respond_to?(:singleton_class?) && defined.singleton_class?
      attached = defined.respond_to?(:attached_object) ? defined.attached_object : nil
      return attached.name if attached.respond_to?(:name) && attached.name
    end
    name = defined.name
    return name if name && !name.start_with?('#<')

    trace.self.is_a?(Module) ? trace.self.name : trace.self.class.name
  rescue StandardError
    nil
  end

  def self.observe_params(entry, trace, symbol)
    declared = @declarations[symbol]
    parameters = trace.parameters
    declared_params = declared ? declared['params'] : []
    parameters.each_with_index do |(kind, name), index|
      next if name.nil?
      next if kind == :block

      value = binding_value(trace, name)
      next if value.equal?(MISSING)

      decl = declared_params[index] || declared_params.find { |param| param['name'] == name.to_s }
      param_name = decl ? decl['name'] : name.to_s
      if %i[rest keyrest].include?(kind)
        values = if value.is_a?(Array)
                   value
                 else
                   (value.is_a?(Hash) ? value.values : [value])
                 end
        values.each do |item|
          record_param_class(entry, param_name, item)
          check_param(symbol, trace, param_name, item, decl) if decl
        end
      else
        record_param_class(entry, param_name, value)
        check_param(symbol, trace, param_name, value, decl) if decl
      end
    end
  end

  def self.observe_return(entry, trace, symbol)
    value = trace.return_value
    return if exception_exit?(value)

    record_return_class(entry, value)
    container = sample_container(value, DEPTH)
    entry['returns']['containers'] << container if container && entry['returns']['containers'].size < MAX_CONTAINERS
    declared = @declarations[symbol]
    check_return(symbol, trace, value, declared) if declared
  end

  def self.exception_exit?(value)
    return false unless value.nil?

    !@raised[Thread.current].nil?
  end

  def self.binding_value(trace, name)
    trace.binding.local_variable_get(name)
  rescue StandardError
    MISSING
  end

  def self.record_param_class(entry, name, value)
    slot = (entry['params'][name] ||= { 'classes' => {} })
    klass = value.class.name || 'anonymous'
    slot['classes'][klass] = slot['classes'].fetch(klass, 0) + 1
    container = sample_container(value, DEPTH)
    slot['container'] = container if container && !slot.key?('container')
  end

  def self.record_return_class(entry, value)
    klass = value.class.name || 'anonymous'
    classes = entry['returns']['classes']
    classes[klass] = classes.fetch(klass, 0) + 1
  end

  def self.sample_container(value, depth)
    return nil if value.is_a?(Numeric) || value.is_a?(String) || value.is_a?(Symbol) ||
                  value == true || value == false || value.nil?
    unless value.is_a?(Array) || value.is_a?(Hash)
      return { 'class' => value.class.name || 'anonymous', 'kind' => 'custom', 'size' => nil }
    end
    return nil if depth <= 0

    if value.is_a?(Array)
      {
        'class' => value.class.name || 'Array', 'kind' => 'Array', 'size' => value.size,
        'elements' => value.first(SAMPLES).map { |item| sample_node(item, depth - 1) }
      }
    else
      {
        'class' => value.class.name || 'Hash', 'kind' => 'Hash', 'size' => value.size,
        'entries' => value.first(SAMPLES).map do |key, item|
          { 'key' => sample_node(key, depth - 1), 'value' => sample_node(item, depth - 1) }
        end
      }
    end
  end

  def self.sample_node(value, depth)
    if depth.positive? && (value.is_a?(Array) || value.is_a?(Hash))
      sample_container(value, depth)
    elsif value.is_a?(Array)
      { 'class' => 'Array', 'kind' => 'Array', 'size' => value.size, 'elements' => [] }
    elsif value.is_a?(Hash)
      { 'class' => 'Hash', 'kind' => 'Hash', 'size' => value.size, 'entries' => [] }
    else
      { 'class' => value.class.name || 'anonymous' }
    end
  end

  def self.check_param(symbol, trace, name, value, declared)
    expected = declared['type']
    return if matches?(value, parse_type(expected, symbol))

    violation = {
      'kind' => 'parameter', 'symbol' => symbol, 'file' => relative(trace.path), 'line' => trace.lineno,
      'param' => name, 'actual' => value.class.name || 'anonymous', 'expected' => expected
    }
    record_violation(violation)
  end

  def self.check_return(symbol, trace, value, declared)
    expected = declared['return_type']
    return if matches?(value, parse_type(expected, symbol))

    violation = {
      'kind' => 'return', 'symbol' => symbol, 'file' => relative(trace.path), 'line' => trace.lineno,
      'actual' => value.class.name || 'anonymous', 'expected' => expected
    }
    record_violation(violation)
  end

  def self.relative(path)
    expanded = File.expand_path(path)
    cwd = File.expand_path(Dir.pwd)
    expanded.start_with?("#{cwd}/") ? expanded.delete_prefix("#{cwd}/") : expanded
  end

  def self.record_violation(violation)
    @violations << violation
    return unless FAIL_FAST

    detail = "#{violation['actual']} is not #{violation['expected']}"
    raise Violation, "#{violation['symbol']} #{violation['kind']} violation: #{detail}"
  end

  def self.parse_type(text, owner = nil)
    text = text.to_s.strip
    parts = split_top(text, '|')
    return { 'kind' => 'union', 'members' => parts.map { |part| parse_type(part, owner) } } if parts.size > 1
    if text.end_with?('?')
      return { 'kind' => 'union',
               'members' => [parse_type(text[0..-2], owner),
                             { 'kind' => 'prim', 'name' => 'nil' }] }
    end

    primitives = {
      'Int' => 'int', 'Integer' => 'int', 'Float' => 'float', 'String' => 'string',
      'Bool' => 'bool', 'bool' => 'bool', 'Boolean' => 'bool', 'Symbol' => 'symbol',
      'Nil' => 'nil', 'nil' => 'nil', 'bot' => 'bot', 'Bot' => 'bot'
    }
    return { 'kind' => 'top' } if %w[untyped void top Top].include?(text)
    return { 'kind' => 'prim', 'name' => primitives[text] } if primitives.key?(text)
    if text == 'self'
      return { 'kind' => 'nominal', 'name' => owner.to_s.split('#').first.to_s.split('.').first,
               'args' => [] }
    end

    if text.start_with?('Tuple(') && text.end_with?(')')
      inner = text[6..-2].to_s
      elems = inner.empty? ? [] : split_top(inner, ',').map { |part| parse_type(part, owner) }
      return { 'kind' => 'tuple', 'elems' => elems }
    end
    if (open = text.index('(')) && text.end_with?(')')
      name = text[0...open]
      inner = text[(open + 1)..-2].to_s
      args = inner.empty? ? [] : split_top(inner, ',').map { |part| parse_type(part, owner) }
      return { 'kind' => 'nominal', 'name' => name, 'args' => args }
    end
    { 'kind' => 'nominal', 'name' => text, 'args' => [] }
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
    when 'prim'
      case type['name']
      when 'int' then value.is_a?(Integer)
      when 'float' then value.is_a?(Float)
      when 'string' then value.is_a?(String)
      when 'bool' then [true, false].include?(value)
      when 'symbol' then value.is_a?(Symbol)
      when 'nil' then value.nil?
      else false
      end
    when 'tuple'
      value.is_a?(Array) && value.size == type['elems'].size
    when 'nominal'
      name = type['name']
      return value.is_a?(Array) if name == 'Array'
      return value.is_a?(Hash) if name == 'Hash'
      return value.is_a?(name) if value.class.ancestors.any? { |ancestor| ancestor.name == name }

      false
    else
      type.key?('kind')
    end
  rescue StandardError
    false
  end

  def self.write_report
    return unless OUT

    report = { 'observations' => @observations, 'violations' => @violations }
    report['c_calls'] = @c_calls if C_CALLS
    File.write(OUT, JSON.generate(report))
  rescue StandardError
    nil
  end
end

TracePoint.new(:call, :return, :raise, :rescue) do |trace|
  case trace.event
  when :raise then TartanRuntime.record_raise(trace)
  when :rescue then TartanRuntime.record_rescue(trace)
  else TartanRuntime.record(trace, trace.event)
  end
end.enable

if TartanRuntime::C_CALLS
  TracePoint.new(:c_call) do |trace|
    TartanRuntime.record_c_call(trace)
  end.enable
end

at_exit { TartanRuntime.write_report }
