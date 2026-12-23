#!/usr/bin/env ruby
# frozen_string_literal: true

# Reports how many proven methods land in the pure IR fragment and re-checks
# every emitted <method>_agrees theorem through `tartan cert --check`.

require 'json'
require 'open3'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
BINARY = File.expand_path(ENV.fetch('TARTAN_BIN', 'bin/tartan'), ROOT)

# Leaf nodes the bridge can encode directly: literals and variables, plus the
# opaque effect nodes whose subexpressions are themselves literals or variables.
define_method(:bridge_leaf?, lambda do |expr|
  return false unless expr.is_a?(Hash)

  case expr['kind']
  when 'literal', 'var', 'ivar_read', 'global_read', 'constant_read'
    true
  when 'call'
    Array(expr['args']).all? { |arg| atomic?(arg) }
  when 'eq_literal', 'responds_to'
    atomic?(expr['subject'])
  when 'ivar_write', 'global_write'
    atomic?(expr['value'])
  else
    false
  end
end)

define_method(:atomic?, lambda do |expr|
  expr.is_a?(Hash) && %w[literal var].include?(expr['kind'])
end)

# Value-producing nodes the bridge encodes as a whole: a phi needs every
# incoming binding to be a plain variable read, and a raise, rescue or loop
# encodes through its own term.
define_method(:bridge_value?, lambda do |expr|
  return false unless expr.is_a?(Hash)

  case expr['kind']
  when 'raise'
    pure_with?(expr['value'], nil)
  when 'rescue'
    pure_with?(expr['body'], nil) && pure_with?(expr['rescue_body'], nil)
  when 'loop'
    pure_with?(expr['condition'], nil) && pure_with?(expr['body'], nil)
  when 'phi'
    Array(expr['incoming']).all? { |value| value.is_a?(Hash) && value['kind'] == 'var' }
  else
    bridge_leaf?(expr)
  end
end)

define_method(:pure_body?, lambda do |expr|
  pure_with?(expr, nil)
end)

define_method(:pure_with?, lambda do |expr, continuation|
  return false unless expr.is_a?(Hash)

  case expr['kind']
  when 'literal', 'var'
    continuation ? pure_with?(continuation, nil) : true
  when 'return', 'raise'
    pure_with?(expr['value'], nil)
  when 'seq'
    pure_sequence?(expr['exprs'], continuation)
  when 'branch'
    pure_branch?(expr, continuation)
  else
    value = expr['kind'] == 'assign' ? expr['value'] : expr
    bridge_value?(value) && (continuation.nil? || pure_with?(continuation, nil))
  end
end)

define_method(:pure_sequence?, lambda do |exprs, continuation|
  return false unless exprs.is_a?(Array)
  return !continuation.nil? && pure_with?(continuation, nil) if exprs.empty?

  rest = exprs.drop(1)
  combined =
    if rest.empty?
      continuation
    elsif continuation.nil?
      rest.size == 1 ? rest.first : { 'kind' => 'seq', 'exprs' => rest }
    else
      { 'kind' => 'seq', 'exprs' => rest + [continuation] }
    end
  pure_with?(exprs.first, combined)
end)

define_method(:pure_branch?, lambda do |expr, continuation|
  subject = expr['subject']
  pure_with?(subject, nil) &&
    case expr['predicate']
    when 'truthy'
      subject.is_a?(Hash) && subject.dig('static_type', 'kind') == 'bool'
    when 'is_a', 'is_nil'
      subject.is_a?(Hash) && subject['kind'] == 'var'
    else
      false
    end &&
    pure_with?(expr['then'], continuation) &&
    pure_with?(expr['else'], continuation)
end)

define_method(:symbol_for, lambda do |method|
  owner = method['owner']
  name = method['name']
  return name if owner.nil? || owner.empty?

  method['class_method'] ? "#{owner}.#{name}" : "#{owner}##{name}"
end)

define_method(:expand_paths, lambda do |args|
  paths = []
  args.each do |arg|
    full = File.expand_path(arg, ROOT)
    unless File.exist?(full)
      warn "check_agrees: no such path: #{arg}"
      exit 2
    end
    if File.directory?(full)
      paths.concat(Dir.glob(File.join(full, '**', '*.{rb,cr}')).select { |path| File.file?(path) }.sort)
    else
      paths << full
    end
  end
  paths.uniq
end)

define_method(:run_tartan, lambda do |*args|
  Open3.capture3(BINARY, *args, chdir: ROOT)
end)

define_method(:check_method, lambda do |method, counters|
  Dir.mktmpdir('tartan-agrees') do |dir|
    method_path = File.join(dir, 'method.json')
    File.write(method_path, JSON.generate(method))
    out, err, status = run_tartan('cert', method_path, '--cert-dir', dir)
    unless status.success?
      if out.include?('verdict     cutoff') || out.include?('verdict     refuted') ||
         err.include?('cannot emit a proof')
        counters[:skipped] += 1
      else
        counters[:failures] += 1
        warn "check_agrees: cert failed for #{symbol_for(method)}: #{(err.empty? ? out : err).strip}"
      end
      next
    end

    bundles = Dir.glob(File.join(dir, '*')).select { |path| File.directory?(path) }
    if bundles.size != 1
      counters[:failures] += 1
      warn "check_agrees: expected one certificate bundle for #{symbol_for(method)}, found #{bundles.size}"
      next
    end

    bundle = bundles.first
    manifest = JSON.parse(File.read(File.join(bundle, 'manifest.json')))
    if manifest['verdict'] != 'proven'
      counters[:skipped] += 1
      next
    end

    counters[:proven] += 1
    unless File.binread(File.join(bundle, 'Module.lean')).include?('_agrees')
      counters[:failures] += 1
      warn "check_agrees: proven pure method #{symbol_for(method)} has no _agrees theorem"
      next
    end

    counters[:agrees] += 1
    if File.binread(File.join(bundle, 'Module.lean')).include?('Expr.effect')
      counters[:hypothesized] += 1
    else
      counters[:compiled] += 1
    end
    check_out, check_err, check_status = run_tartan('cert', '--check', bundle)
    if check_status.success?
      counters[:checked] += 1
    else
      counters[:failures] += 1
      detail = (check_err.empty? ? check_out : check_err).strip
      warn "check_agrees: cert --check failed for #{symbol_for(method)}: #{detail}"
    end
  end
end)

define_method(:audit_file, lambda do |path, counters|
  out, err, = run_tartan('ir', path, '--format', 'json')
  if out.strip.empty?
    counters[:failures] += 1
    warn "check_agrees: could not translate #{path}: #{err.strip}"
    return
  end

  methods = JSON.parse(out)
  methods.each do |method|
    next unless pure_body?(method['body'])

    counters[:pure] += 1
    check_method(method, counters)
  end
rescue JSON::ParserError => e
  counters[:failures] += 1
  warn "check_agrees: invalid IR JSON for #{path}: #{e.message}"
end)

unless File.executable?(BINARY)
  warn "check_agrees: tartan binary not found: #{BINARY}"
  exit 2
end

args = ARGV.empty? ? ['src'] : ARGV
files = expand_paths(args)
if files.empty?
  warn 'check_agrees: no Ruby or Crystal files found'
  exit 2
end

counters = Hash.new(0)
files.each { |path| audit_file(path, counters) }
puts "check_agrees: files=#{files.size} pure=#{counters[:pure]} proven=#{counters[:proven]} " \
     "agrees=#{counters[:agrees]} compiled=#{counters[:compiled]} " \
     "hypothesized=#{counters[:hypothesized]} cutoffs=#{counters[:skipped]} " \
     "checked=#{counters[:checked]} failures=#{counters[:failures]}"
exit(counters[:failures].zero? ? 0 : 1)
