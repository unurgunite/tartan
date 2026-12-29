#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

# Dumps YARV instruction sequences as JSON and cross-checks the opcode stream
# against `ruby --dump=insns`. The dump is the input of `tartan yarv-audit`.

USAGE = <<~TEXT
  Usage: ruby scripts/yarv_dump.rb PATH.rb [--out FILE] [--cross-check]
         ruby scripts/yarv_dump.rb --self-test

  Compiles PATH.rb with RubyVM::InstructionSequence and writes the flattened
  iseq tree as JSON. --cross-check compares every iseq's opcode list with the
  text disassembly and exits 1 on a mismatch.
TEXT

# Raised when the two dumps disagree.
class DumpMismatch < StandardError; end

def instruction_entry(item, line, index, path, run_ruby, iseqs)
  opcode = item[0].to_s
  calldata = nil
  operands = []
  item[1..].each do |operand|
    if calldata_hash?(operand)
      calldata = {
        'mid' => operand['mid'].to_s,
        'flag' => operand['flag'].to_i,
        'orig_argc' => operand['orig_argc'].to_i
      }
    elsif nested_iseq?(operand)
      child = register(operand, path, run_ruby, iseqs)
      operands << { 'iseq_id' => child['id'] }
    else
      operands << json_safe(operand)
    end
  end
  entry = {
    'index' => index,
    'opcode' => opcode,
    'operands' => operands,
    'line' => line
  }
  entry['calldata'] = calldata if calldata
  entry
end

def calldata_hash?(value)
  value.is_a?(Hash) && value.key?('mid') && value.key?('flag')
end

def nested_iseq?(value)
  value.is_a?(Array) && value[0] == 'YARVInstructionSequence/SimpleDataFormat'
end

def main(argv)
  if argv.include?('-h') || argv.include?('--help')
    puts USAGE
    return 0
  end
  if argv.include?('--self-test')
    self_check(RbConfig.ruby)
    return 0
  end
  out = nil
  cross = false
  paths = []
  index = 0
  while index < argv.size
    arg = argv[index]
    if arg == '--out'
      out = argv[index + 1]
      raise '--out requires a path' unless out

      index += 2
    elsif arg == '--cross-check'
      cross = true
      index += 1
    elsif arg.start_with?('-')
      raise "unknown option #{arg}"
    else
      paths << arg
      index += 1
    end
  end
  raise 'expected one Ruby source path' unless paths.size == 1

  path = paths[0]
  raise "no such file: #{path}" unless File.file?(path)

  document = dump_file(path, RbConfig.ruby)
  compare_disassembly(document, disassemble(path, RbConfig.ruby)) if cross
  text = JSON.pretty_generate(document)
  if out
    File.write(out, "#{text}\n")
  else
    puts text
  end
  0
rescue DumpMismatch => error
  warn "yarv_dump: cross-check mismatch: #{error.message}"
  1
rescue StandardError => error
  warn "yarv_dump: #{error.message}"
  2
end

def self_check(run_ruby)
  Dir.mktmpdir do |dir|
    sample = File.join(dir, 'sample.rb')
    File.write(sample, <<~RUBY)
      def add(a, b)
        a + b
      end

      def choose(x)
        if x.is_a?(String)
          x.length
        else
          0
        end
      end
    RUBY
    document = dump_file(sample, run_ruby)
    raise 'expected three iseqs' unless document['iseqs'].size == 3
    raise 'expected two methods' unless document['iseqs'].count { |i| i['type'] == 'method' } == 2

    check_cross_check(sample, document, run_ruby)
    tampered = JSON.parse(JSON.generate(document))
    tampered['iseqs'][1]['instructions'][0]['opcode'] = 'bogus'
    begin
      compare_disassembly(tampered, disassemble(sample, run_ruby))
      raise 'tampered opcode was not caught'
    rescue DumpMismatch
      nil
    end
  end
  puts 'yarv_dump self-test: flattened tree, cross-check and mismatch caught'
end

def dump_file(path, run_ruby)
  flatten(compile_file(path, run_ruby), display_path(path), run_ruby)
end

# Compiles in a child so the dump reflects the Ruby that will run the audit.
def compile_file(path, run_ruby)
  script = 'print JSON.generate(RubyVM::InstructionSequence.compile_file(ARGV[0]).to_a)'
  output, error, status = Open3.capture3({ 'RUBYOPT' => nil }, run_ruby, '--disable-gems', '-rjson', '-e', script, path)
  raise "compile failed (#{status.exitstatus}): #{error}" unless status.success?

  JSON.parse(output)
end

def check_cross_check(sample, document, run_ruby)
  compare_disassembly(document, disassemble(sample, run_ruby))
end

def compare_disassembly(document, sections)
  ours = document['iseqs'].map do |iseq|
    opcodes = iseq['instructions'].map { |instruction| instruction['opcode'] }
    { 'name' => iseq['name'], 'opcodes' => opcodes }
  end
  raise DumpMismatch, "iseq count #{ours.size} != #{sections.size}" if ours.size != sections.size

  ours.each_with_index do |iseq, index|
    other = sections[index]
    next if iseq['name'] == other['name'] && iseq['opcodes'] == other['opcodes']

    raise DumpMismatch, "iseq #{index} #{iseq['name']} differs from #{other['name']}"
  end
end

def disassemble(path, run_ruby)
  output, error, status = Open3.capture3({ 'RUBYOPT' => nil }, run_ruby, '--disable-gems', '--dump=insns', path)
  raise "disassembly failed (#{status.exitstatus}): #{error}" unless status.success?

  parse_disassembly(output)
end

def parse_disassembly(text)
  sections = []
  current = nil
  text.each_line do |line|
    if (match = line.match(/^== disasm: #<ISeq:(.+?)@/))
      current = { 'name' => match[1], 'opcodes' => [] }
      sections << current
    elsif current && (match = line.match(/^\d{4}\s+(\S+)/))
      current['opcodes'] << match[1]
    end
  end
  sections
end

def flatten(root, path, run_ruby)
  iseqs = []
  register(root, path, run_ruby, iseqs)
  {
    'schema_version' => 1,
    'path' => path,
    'iseqs' => iseqs
  }
end

def register(iseq, path, run_ruby, iseqs)
  id = iseqs.size
  entry = {
    'id' => id,
    'name' => iseq[5].to_s,
    'type' => iseq[9].to_s,
    'path' => display_path(iseq[7] || iseq[6] || path),
    'first_lineno' => iseq[8],
    'locals' => (iseq[10] || []).map(&:to_s),
    'params' => json_safe(iseq[11] || {}),
    'catch_table' => json_safe(iseq[12] || []),
    'labels' => {},
    'instructions' => []
  }
  iseqs << entry
  body = iseq[13] || []
  labels = {}
  instructions = entry['instructions']
  line = entry['first_lineno']
  body.each do |item|
    case item
    when Integer
      line = item
    when Symbol, String
      name = item.to_s
      labels[name] = instructions.size unless name.start_with?('RUBY_EVENT_')
    when Array
      instructions << instruction_entry(item, line, instructions.size, path, run_ruby, iseqs)
    end
  end
  entry['labels'] = labels
  entry
end

def json_safe(value)
  case value
  when Hash
    value.each_with_object({}) { |(key, item), result| result[key.to_s] = json_safe(item) }
  when Array
    value.map { |item| json_safe(item) }
  when Symbol
    { 'symbol' => value.to_s }
  else
    value
  end
end

# Reports use a path relative to the working directory, so the same checkout
# yields the same JSON on any machine. Paths outside it get a leading '..',
# matching crystal's Path#relative_to (which every path joins to).
def display_path(path)
  absolute = File.expand_path(path)
  Pathname.new(absolute).relative_path_from(Pathname.new(Dir.pwd)).to_s
end

exit main(ARGV) if $PROGRAM_NAME == __FILE__
