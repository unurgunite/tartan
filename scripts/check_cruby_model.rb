#!/usr/bin/env ruby
# frozen_string_literal: true

# Compares the Tartan.CRuby Lean model with real CRuby values on a finite grid.
#
# Builds a small C extension against the headers of the running Ruby, calls
# RB_TYPE_P, RARRAY_LEN and RSTRING_LEN on real VALUEs, evaluates the same grid
# through the Lean model and compares the two observations. A mismatch names
# the case, the runtime value and the model value. --check fails when the
# number of compared cases falls below scripts/cruby_model.json or mismatches
# rise above it. Exit codes: 0 agreement and baseline met, 1 mismatch or
# baseline violation, 2 setup error.

require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
LEAN_DIR = File.join(ROOT, 'lean')
BASELINE = File.expand_path('cruby_model.json', __dir__)
SCHEMA_VERSION = 1

TYPES = %w[nil false true fixnum flonum staticSymbol object array string].freeze

# Each entry pairs the input name with the Ruby value and the Lean term that
# models it. The same list drives both sides of the comparison.
INPUTS = [
  ['nil', -> {}, 'VALUE.qNil'],
  ['false', -> { false }, 'VALUE.qFalse'],
  ['true', -> { true }, 'VALUE.qTrue'],
  ['fixnum0', -> { 0 }, 'VALUE.fixnum 0'],
  ['fixnum1', -> { 1 }, 'VALUE.fixnum 1'],
  ['fixnum-1', -> { -1 }, 'VALUE.fixnum (-1)'],
  ['flonum0', -> { 0.0 }, 'VALUE.flonum 0'],
  ['flonum1', -> { 1.5 }, 'VALUE.flonum 1'],
  ['symbol', -> { :a }, 'VALUE.staticSymbol 1'],
  ['object', -> { Object.new }, 'obj'],
  ['array0', -> { [] }, 'arr 0'],
  ['array1', -> { [1] }, 'arr 1'],
  ['array3', -> { [1, 2, 3] }, 'arr 3'],
  ['array3f', -> { [1, 2, 3].freeze }, '(arr 3).freeze'],
  ['string0', -> { '' }, 'str 0'],
  ['string3', -> { 'abc' }, 'str 3'],
  ['string3f', -> { 'abc' }, '(str 3).freeze']
].freeze

C_SOURCE = <<~C
  #include <ruby.h>

  static VALUE fidelity_mask(VALUE self, VALUE value) {
    unsigned long mask = 0;
    if (RB_TYPE_P(value, T_NIL)) mask |= 1UL << 0;
    if (RB_TYPE_P(value, T_FALSE)) mask |= 1UL << 1;
    if (RB_TYPE_P(value, T_TRUE)) mask |= 1UL << 2;
    if (RB_TYPE_P(value, T_FIXNUM)) mask |= 1UL << 3;
    if (RB_TYPE_P(value, T_FLOAT)) mask |= 1UL << 4;
    if (RB_TYPE_P(value, T_SYMBOL)) mask |= 1UL << 5;
    if (RB_TYPE_P(value, T_OBJECT)) mask |= 1UL << 6;
    if (RB_TYPE_P(value, T_ARRAY)) mask |= 1UL << 7;
    if (RB_TYPE_P(value, T_STRING)) mask |= 1UL << 8;
    return ULONG2NUM(mask);
  }

  static VALUE fidelity_array_len(VALUE self, VALUE value) {
    if (!RB_TYPE_P(value, T_ARRAY)) return Qnil;
    return LONG2NUM(RARRAY_LEN(value));
  }

  static VALUE fidelity_string_len(VALUE self, VALUE value) {
    if (!RB_TYPE_P(value, T_STRING)) return Qnil;
    return LONG2NUM(RSTRING_LEN(value));
  }

  void Init_cruby_model_fidelity(void) {
    VALUE module = rb_define_module("CrubyModelFidelity");
    rb_define_singleton_method(module, "mask", fidelity_mask, 1);
    rb_define_singleton_method(module, "array_len", fidelity_array_len, 1);
    rb_define_singleton_method(module, "string_len", fidelity_string_len, 1);
  }
C

def main(argv)
  options = { check: false, write: false, json: false, self_test: false }
  argv.each do |argument|
    case argument
    when '--check' then options[:check] = true
    when '--write-baseline' then options[:write] = true
    when '--json' then options[:json] = true
    when '--self-test' then options[:self_test] = true
    when '-h', '--help'
      puts 'usage: ruby scripts/check_cruby_model.rb [--check | --write-baseline] [--json] [--self-test]'
      return 0
    else
      warn "cruby_model: unknown option #{argument}"
      return 2
    end
  end
  return self_test if options[:self_test]

  run(options)
end

def self_test
  runtime = {
    'type|nil|nil' => 'true',
    'type|nil|array' => 'false',
    'arrayLen|array3' => 'some 3',
    'stringLen|string3' => 'some 3'
  }
  compared, mismatches = compare_rows(runtime, runtime.dup)
  raise "clean rows reported #{mismatches.size} mismatches" unless compared == 4 && mismatches.empty?

  model = runtime.merge('type|nil|array' => 'true')
  compared, mismatches = compare_rows(runtime, model)
  raise 'flipped tag was not caught' unless compared == 4 && mismatches.size == 1

  first = mismatches.first
  unless first['case'] == 'type|nil|array' && first['runtime'] == 'false' && first['model'] == 'true'
    raise "mismatch lost its detail: #{first.inspect}"
  end

  model = runtime.merge('arrayLen|array3' => 'none')
  _compared, mismatches = compare_rows(runtime, model)
  raise 'length mismatch was not caught' unless mismatches.any? { |row| row['case'] == 'arrayLen|array3' }

  base = { 'compared' => 4, 'mismatches' => 0 }
  raise 'baseline drop not caught' unless baseline_problems(base, { compared: 3, mismatches: 0 }).any?
  raise 'baseline mismatch rise not caught' unless baseline_problems(base, { compared: 4, mismatches: 1 }).any?
  raise 'clean baseline rejected' unless baseline_problems(base, { compared: 4, mismatches: 0 }).empty?

  parsed = parse_lean_rows("type|nil|nil|true\narrayLen|array3|some 3\n")
  expected = { 'type|nil|nil' => 'true', 'arrayLen|array3' => 'some 3' }
  raise "lean parser lost keys: #{parsed.inspect}" unless parsed == expected

  text = lean_module
  missing = INPUTS.reject { |name, _value, _term| text.include?("(\"#{name}\",") }
  raise "lean module missed inputs: #{missing.map(&:first).join(', ')}" unless missing.empty?

  puts 'cruby_model self-test: mismatch, baseline and parser cases passed'
  0
end

def run(options)
  lake = ENV['LAKE'] || find_executable('lake')
  unless lake
    warn 'cruby_model: lake is not on PATH'
    return 2
  end
  begin
    runtime = runtime_rows
    model = lean_rows(lake)
  rescue StandardError => error
    warn "cruby_model: #{error.message}"
    return 2
  end
  compared, mismatches = compare_rows(runtime, model)
  measured = {
    'ruby_version' => RUBY_VERSION,
    'inputs' => INPUTS.size,
    'types' => TYPES.size,
    'type_checks' => INPUTS.size * TYPES.size,
    'length_checks' => INPUTS.size * 2,
    'compared' => compared,
    'mismatches' => mismatches.size
  }
  if options[:json]
    puts JSON.pretty_generate(measured.merge('schema_version' => SCHEMA_VERSION, 'mismatch_cases' => mismatches))
  else
    puts "cruby_model: Ruby #{RUBY_VERSION}, #{INPUTS.size} inputs, #{TYPES.size} tags, " \
         "#{compared} compared cases, #{mismatches.size} mismatches"
    mismatches.each do |row|
      puts "cruby_model: mismatch #{row['case']}: runtime=#{row['runtime']} model=#{row['model']}"
    end
  end
  return 1 unless mismatches.empty?

  if options[:write]
    File.write(BASELINE, "#{JSON.pretty_generate(measured.merge('schema_version' => SCHEMA_VERSION))}\n")
    puts "cruby_model: wrote #{File.basename(BASELINE)}"
    return 0
  end
  return 0 unless options[:check]

  check_baseline(measured)
end

def check_baseline(measured)
  unless File.file?(BASELINE)
    warn "cruby_model: missing #{BASELINE}; run --write-baseline"
    return 2
  end
  baseline = JSON.parse(File.read(BASELINE))
  problems = baseline_problems(baseline, { compared: measured['compared'], mismatches: measured['mismatches'] })
  unless problems.empty?
    problems.each { |problem| warn "cruby_model: #{problem}" }
    return 1
  end
  puts 'cruby_model: baseline met'
  0
end

def baseline_problems(baseline, measured)
  problems = []
  if measured[:compared] < baseline['compared'].to_i
    problems << "compared cases fell from #{baseline['compared']} to #{measured[:compared]}"
  end
  if measured[:mismatches] > baseline['mismatches'].to_i
    problems << "mismatches rose from #{baseline['mismatches']} to #{measured[:mismatches]}"
  end
  problems
end

def runtime_rows
  Dir.mktmpdir('tartan-cruby-model') do |dir|
    build_extension(dir)
    $LOAD_PATH.unshift(dir)
    require 'cruby_model_fidelity'
    collect_runtime_rows(CrubyModelFidelity)
  end
end

def build_extension(dir)
  File.write(File.join(dir, 'extconf.rb'), "require 'mkmf'\ncreate_makefile('cruby_model_fidelity')\n")
  File.write(File.join(dir, 'cruby_model_fidelity.c'), C_SOURCE)
  run_command([RbConfig.ruby, 'extconf.rb'], dir, 'extconf')
  run_command([ENV['MAKE'] || RbConfig::CONFIG['MAKE'] || 'make'], dir, 'make')
end

def run_command(command, dir, label)
  output, error, status = Open3.capture3(*command, chdir: dir)
  return if status.success?

  raise "#{label} failed: #{output}#{error}"
end

def collect_runtime_rows(mod)
  INPUTS.each_with_object({}) do |(name, value_proc, _term), rows|
    value = value_proc.call
    mask = mod.mask(value).to_i
    TYPES.each_with_index do |tag, index|
      rows["type|#{name}|#{tag}"] = mask.nobits?(1 << index) ? 'false' : 'true'
    end
    rows["arrayLen|#{name}"] = option_text(mod.array_len(value))
    rows["stringLen|#{name}"] = option_text(mod.string_len(value))
  end
end

def option_text(value)
  value.nil? ? 'none' : "some #{value}"
end

def lean_rows(lake)
  Dir.mktmpdir('tartan-cruby-lean') do |dir|
    path = File.join(dir, 'cruby_model_check.lean')
    File.write(path, lean_module)
    output, error, status = Open3.capture3(lake, 'env', 'lean', path, chdir: LEAN_DIR)
    raise "lake env lean failed: #{error}#{output}" unless status.success?

    parse_lean_rows(output)
  end
end

def parse_lean_rows(text)
  text.each_line.with_object({}) do |line, rows|
    stripped = line.strip
    next if stripped.empty?

    parts = stripped.split('|')
    case parts.size
    when 4 then rows["#{parts[0]}|#{parts[1]}|#{parts[2]}"] = parts[3]
    when 3 then rows["#{parts[0]}|#{parts[1]}"] = parts[2]
    else raise "unexpected Lean output line: #{stripped}"
    end
  end
end

def compare_rows(runtime, model)
  keys = (runtime.keys | model.keys).sort
  mismatches = keys.filter_map do |key|
    runtime_value = runtime[key]
    model_value = model[key]
    next if runtime_value == model_value

    { 'case' => key, 'runtime' => runtime_value, 'model' => model_value }
  end
  [keys.size, mismatches]
end

def find_executable(name)
  ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).each do |dir|
    candidate = File.join(dir, name)
    return candidate if File.executable?(candidate) && !File.directory?(candidate)
  end
  nil
end

def lean_module
  rows = INPUTS.map { |name, _value, term| "    (\"#{name}\", #{term})" }.join(",\n")
  type_lines = TYPES.map do |tag|
    "    IO.println s!\"type|{name}|#{tag}|{value.rbTypeP RubyType.#{tag}}\""
  end.join("\n")
  <<~LEAN
    import Tartan.CRuby
    open Tartan.CRuby

    private def basic0 : RBasic := { klass := "Object", shapeId := 0, frozen := false }
    private def arr (n : Nat) : VALUE := VALUE.heap (.array { basic := basic0, length := n, capacity := n })
    private def str (n : Nat) : VALUE := VALUE.heap (.string { basic := basic0, length := n, capacity := n })
    private def obj : VALUE := VALUE.heap (.object { basic := basic0, ivarCount := 0 })

    private def optionText : Option Nat → String
      | some n => s!"some {n}"
      | none => "none"

    private def inputs : List (String × VALUE) :=
      [
    #{rows}
      ]

    #eval do
      for (name, value) in inputs do
    #{type_lines}
        IO.println s!"arrayLen|{name}|{optionText value.rarrayLen?}"
        IO.println s!"stringLen|{name}|{optionText value.rstringLen?}"
  LEAN
end

exit main(ARGV)
