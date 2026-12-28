#!/usr/bin/env ruby
# frozen_string_literal: true

# YARV instruction table read from CRuby's insns.def and stack-effect check
# over `ruby --dump=insns` output.
#
# The stack effect of every instruction is CRuby's own contract: the
# `(operands) (pops) (rets)` header plus the `// attr rb_snum_t sp_inc = ...`
# pragma in insns.def. Headers using `...` in pops or pushes are variadic and
# follow the declared `sp_inc` (send-like opcodes compute it from the calldata
# `argc` and the `BLOCKARG`/`FORWARDING` flags). This script parses that file
# into a table, prints it as JSON or text, and applies the pops/pushes to a
# bytecode dump to check that the stack depth never goes below zero and
# matches the entry depth at every `leave`. Unknown instructions are counted,
# never silently dropped.
#
# Exit codes: 0 every dump balances, 1 a stack candidate was found or the table
# differs from the baseline, 2 setup or option error.

require 'json'
require 'open3'
require 'optparse'

ROOT = File.expand_path('..', __dir__)
DEFAULT_CACHE = ENV.fetch('TARTAN_CRUBY_CACHE', File.join(Dir.home, '.cache', 'tartan', 'cruby'))
DEFAULT_CORPUS = File.join(DEFAULT_CACHE, 'ruby-4.0.3')
DEFAULT_BASELINE = File.join(__dir__, 'yarv_insns.json')
CORPUS_RUBY = File.join(ROOT, 'corpus', 'ruby')
SAMPLES_RUBY = File.join(ROOT, 'samples', 'ruby')

# Operand unifications defined in defs/opt_operand.def: the specialized
# instruction name carries the fixed operand, and its pops/pushes equal the
# base instruction's.
OPERAND_UNIFICATIONS = {
  'getlocal_WC_0' => 'getlocal',
  'getlocal_WC_1' => 'getlocal',
  'setlocal_WC_0' => 'setlocal',
  'setlocal_WC_1' => 'setlocal',
  'putobject_INT2FIX_0_' => 'putobject',
  'putobject_INT2FIX_1_' => 'putobject'
}.freeze

INSN_HEADER = /^DEFINE_INSN(?:_IF\((\w+)\))?\s*\n\s*(\w+)\s*\n\(([^)]*)\)\s*\n\(([^)]*)\)\s*\n\(([^)]*)\)\s*\n/
# Pragma lines sit between the header and the opening brace, so stop the body
# scan at the `{` that starts the instruction body.
PRAGMA = %r{//\s*attr\s+\S+\s+(\w+)\s*=\s*([^;]+);}
PRAGMA_SCAN = Regexp.new('\\A((?:(?![{/]).|/(?!\\*)|/\\*(?:[^*]|\\*(?!/))*\\*/)*)', Regexp::MULTILINE)
INSN_LINE = /^(\d{4}) (\S+)(.*)$/
ISEQ_HEADER = /^== disasm: #<ISeq:(.+?)@(.+?):(\d+)(?: \(.*?\))?\)?(.*)>$/

# One instruction as declared in insns.def.
class YarvInstruction
  attr_accessor :condition
  attr_reader :name, :operands, :pops, :pushes, :sp_inc

  def initialize(name, operands, pops, pushes, attributes)
    @name = name
    @operands = operands
    @pops = pops
    @pushes = pushes
    @sp_inc = attributes['sp_inc']
    @condition = nil
  end

  # Stack delta for a non-variadic instruction without an sp_inc pragma.
  def static_delta
    return nil if variadic?

    @pushes.split(',').size - @pops.split(',').size
  end

  # Header pops/pushes are literal counts unless the header uses `...`.
  def variadic?
    @pops.include?('...') || @pushes.include?('...')
  end

  def to_h
    {
      'name' => @name,
      'operands' => @operands,
      'pops' => @pops,
      'pushes' => @pushes,
      'sp_inc' => @sp_inc,
      'condition' => @condition
    }.compact
  end

  # Copy with the specialized instruction's own name; pops and pushes stay the
  # base instruction's contract.
  def renamed(name)
    copy = YarvInstruction.new(name, @operands, @pops, @pushes, { 'sp_inc' => @sp_inc }.compact)
    copy.condition = @condition
    copy
  end
end

# Parses insns.def into a name => YarvInstruction map.
module YarvInsns
  module_function

  # Load the table from a CRuby tree; the tree is pinned by the same tag as
  # the CRuby corpus (`~/.cache/tartan/cruby/ruby-4.0.3`).
  def load(corpus = DEFAULT_CORPUS)
    path = File.join(corpus, 'insns.def')
    raise OptionError, "insns.def not found under #{corpus}" unless File.file?(path)

    source = File.read(path)
    table = expand_unified(parse(source))
    raise OptionError, "parsed #{table.size} instructions, insns.def has #{count(source)}" if table.size < count(source)

    table
  end

  # Add the operand-unification names (getlocal_WC_0, putobject_INT2FIX_1_, ...)
  # pointing at their base instruction.
  def expand_unified(instructions)
    OPERAND_UNIFICATIONS.each do |unified, base|
      next unless instructions[base]
      next if instructions[unified]

      instructions[unified] = instructions[base].renamed(unified)
    end
    instructions
  end

  def parse(source)
    instructions = {}
    source.to_enum(:scan, INSN_HEADER).each do
      md = Regexp.last_match
      body = pragma_block(source[md.end(0)..].to_s)
      attributes = pragmas(body)
      name = md[2]
      pops = md[4].strip
      pushes = md[5].strip
      condition = md[1]
      instruction = YarvInstruction.new(name, operand_names(md[3]), pops, pushes, attributes)
      instruction.condition = condition if condition
      instruction.condition = 'SUPPORT_JOKE' if body[/attr\s+bool\s+supported_joke\s*=\s*true/]
      instructions[name] = instruction
    end
    instructions
  end

  # Operand entries look like `rb_num_t num` or `CALL_DATA cd`; `...` and
  # `void` are not operand names.
  def operand_names(text)
    text.split(',').map(&:strip).reject { |part| part.empty? || part == 'void' || part == '...' }
  end

  # The lines between the header and the body's opening brace.
  def pragma_block(rest)
    rest[PRAGMA_SCAN, 1] || ''
  end

  def pragmas(body)
    body.scan(PRAGMA).to_h { |name, expr| [name, expr.strip] }
  end

  def count(source)
    source.scan(/^DEFINE_INSN/).size
  end

  class OptionError < StandardError; end
end

# One instruction line of a `ruby --dump=insns` dump.
class DumpInstruction
  attr_reader :iseq, :offset, :opcode, :operands, :source_line

  def initialize(iseq, offset, opcode, operands, source_line)
    @iseq = iseq
    @offset = offset
    @opcode = opcode
    @operands = operands
    @source_line = source_line
  end
end

# Applies pops/pushes from the instruction table to a dump.
class StackCheck
  Candidate = Struct.new(:file, :line, :iseq, :depth, :opcode, :message, keyword_init: true)
  SP_INC_PRECEDENCE = {
    '|' => 1, '&' => 2, '==' => 3, '<' => 3, '>' => 3, '<=' => 3, '>=' => 3, '+' => 4, '-' => 4, '*' => 5
  }.freeze

  attr_reader :files, :candidates, :unknown

  def initialize(table)
    @table = table
    @files = 0
    @candidates = []
    @unknown = Hash.new(0)
  end

  # Parse ruby --dump=insns output and check every instruction sequence.
  def check_dump(file, text)
    @files += 1
    each_iseq(text) do |iseq, lines|
      check_iseq(file, iseq, lines)
    end
    self
  end

  private

  def each_iseq(text)
    iseq = nil
    lines = []
    text.each_line do |raw|
      if raw.start_with?('== disasm: ')
        yield iseq, lines if iseq
        iseq = raw[/ISeq:(.+?)@/, 1] || '<iseq>'
        lines = []
      elsif iseq && (md = INSN_LINE.match(raw.chomp))
        lines << { md: md, raw: raw, line: source_line_of(md[3]) }
      end
    end
    yield iseq, lines if iseq
  end

  def source_line_of(rest)
    rest[/\( *(\d+)\)(?:\[\w+\])? *\z/, 1].to_i
  end

  # `leave` returns the value on top of the frame: every path to it must hold
  # exactly one value. Branching sequences are walked as a graph from offset 0
  # with an empty stack; straight-line ones are a single pass. A `send` with an
  # inline block pushes two values when it installs the block, so the next
  # offset is the bytecode width of the current instruction, computed from
  # the instruction's declared operand count when the dump does not carry it.
  def check_iseq(file, iseq, lines)
    entries = lines.map do |entry|
      md = entry[:md]
      { offset: md[1].to_i, opcode: md[2], operands: md[3].sub(/\( *\d+\)(?:\[\w+\])? *\z/, '').strip,
        line: entry[:line] }
    end
    return if entries.empty?
    return check_linear(file, iseq, entries) unless control_flow?(entries)

    check_graph(file, iseq, entries)
  end

  def control_flow?(entries)
    entries.any? { |entry| %w[jump branchif branchunless branchnil].include?(entry[:opcode]) }
  end

  def check_linear(file, iseq, entries)
    depth = 0
    entries.each do |entry|
      if entry[:opcode] == 'leave'
        report_leave(file, iseq, entry, depth)
        break
      else
        depth = apply(file, iseq, format_offset(entry[:offset]), entry[:opcode], entry[:operands], entry[:line], depth)
        break unless depth
      end
    end
  end

  # Walk the bytecode as a graph: a worklist of (offset, depth) starts at the
  # first instruction with an empty stack; branches enqueue their targets.
  def check_graph(file, iseq, entries)
    by_offset = entries.to_h { |entry| [entry[:offset], entry] }
    next_offset = entries.each_cons(2).to_h { |entry, following| [entry[:offset], following[:offset]] }
    seen = {}
    work = [[entries.first[:offset], 0]]
    until work.empty?
      offset, depth = work.pop
      entry = by_offset[offset]
      next unless entry

      key = [offset, depth]
      next if seen[key]

      seen[key] = true

      depth = step_graph(file, iseq, entry, depth, by_offset, work)
      work << [next_offset[offset], depth] if depth && next_offset[offset]
    end
  end

  def step_graph(file, iseq, entry, depth, by_offset, work)
    offset = entry[:offset]
    opcode = entry[:opcode]
    operands = entry[:operands]
    line = entry[:line]
    case opcode
    when 'leave'
      report_leave(file, iseq, entry, depth)
      return nil
    when 'jump'
      work << [operands.to_i, depth] if by_offset[operands.to_i]
      return nil
    when 'branchif', 'branchunless', 'branchnil'
      depth = apply(file, iseq, format_offset(offset), opcode, operands, line, depth)
      work << [operands.to_i, depth] if by_offset[operands.to_i]
      return depth
    end
    apply(file, iseq, format_offset(offset), opcode, operands, line, depth)
  end

  def apply(file, iseq, offset, opcode, operands, source_line, depth)
    delta = delta_for(opcode, operands)
    delta = 0 if delta.nil?
    following = depth + delta
    if following.negative?
      check_below_zero(file, iseq, offset, opcode, source_line, depth, following)
      return nil
    end

    following
  end

  def check_below_zero(file, iseq, offset, opcode, source_line, depth, below)
    return unless below.negative?

    @candidates << Candidate.new(
      file: file, line: source_line, iseq: iseq, depth: depth, opcode: opcode,
      message: "#{opcode} at #{offset} pops values from a stack of #{depth}"
    )
  end

  def report_leave(file, iseq, entry, depth)
    return if depth == 1

    @candidates << Candidate.new(
      file: file, line: entry[:line], iseq: iseq, depth: depth, opcode: 'leave',
      message: "leave at #{format_offset(entry[:offset])} leaves stack depth #{depth}, expected 1"
    )
  end

  def format_offset(offset)
    offset.to_s.rjust(4, '0')
  end

  # Difference between the stack depth after and before the instruction.
  # Fixed-arity instructions use `pushes - pops`. Variadic ones use their
  # declared `sp_inc`: send-like opcodes are computed from the calldata, the
  # rest from the operand numbers and the small arithmetic grammar.
  def delta_for(opcode, operands)
    instruction = @table[opcode]
    unless instruction
      @unknown[opcode] += 1
      return 0
    end
    return instruction.static_delta unless instruction.variadic?
    return variadic_delta(opcode, operands) if sendish?(opcode)
    return numeric_sp_inc(instruction, operands) if instruction.sp_inc

    nil
  end

  # `sp_inc` pragmas like `1 - (rb_snum_t)num` or
  # `(rb_snum_t)num - 1 + (flag & 1 ? 1 : 0)` are evaluated with the numeric
  # operands printed after the opcode. Only that small grammar is accepted.
  def numeric_sp_inc(instruction, operands)
    numbers = operands.scan(/-?\d+/).map(&:to_i)
    names = instruction.operands.map { |operand| operand.split.last }
    env = names.zip(numbers).to_h
    expr = instruction.sp_inc
    return nil unless expr.match?(/\A[\d\s+\-*()&|?:<>a-zA-Z_]+\z/)

    ruby = expr.gsub('flag & 1 ? 1 : 0', '((flag & 1) == 0 ? 0 : 1)')
    ruby = ruby.gsub('(rb_snum_t)', '').gsub(/\b(bf->argc)\b/, 'argc')
    ruby = ruby.gsub(/\b(num|argc|cnt|flag|n|opt)\b/) do |name|
      value = env[name]
      raise "unknown operand #{name}" if value.nil?

      value.to_s
    end
    raise "unsupported sp_inc #{expr}" if ruby.match?(/[^\d\s+\-*()?:<>&|=]/)

    evaluate_sp_inc(ruby)
  rescue StandardError
    nil
  end

  # Evaluates the arithmetic expression left after operand substitution.
  # Only integer literals, parentheses and the operators used in sp_inc
  # pragmas are accepted; there is no Ruby evaluation.
  def evaluate_sp_inc(source)
    tokens = source.scan(/\d+|==|<=|>=|[+\-*()&|<>?:]/)
    raise "unsupported sp_inc #{source}" unless tokens.join == source.gsub(/\s+/, '')

    value, index = parse_sp_inc(tokens, 0, 0)
    raise "unsupported sp_inc #{source}" unless index == tokens.size

    value
  end

  def parse_sp_inc(tokens, index, min_precedence)
    token = tokens[index]
    if token == '('
      value, index = parse_sp_inc(tokens, index + 1, 0)
      raise 'unsupported sp_inc' unless tokens[index] == ')'

      index += 1
    elsif token == '-'
      value, index = parse_sp_inc(tokens, index + 1, 6)
      value = -value
    elsif token&.match?(/\A\d+\z/)
      value = token.to_i
      index += 1
    else
      raise 'unsupported sp_inc'
    end

    while (operator = tokens[index])
      if operator == '?'
        break if min_precedence.positive?

        left, index = parse_sp_inc(tokens, index + 1, 0)
        raise 'unsupported sp_inc' unless tokens[index] == ':'

        right, index = parse_sp_inc(tokens, index + 1, 0)
        value = value.zero? ? right : left
        next
      end

      precedence = SP_INC_PRECEDENCE[operator]
      break if precedence.nil? || precedence < min_precedence

      right, index = parse_sp_inc(tokens, index + 1, precedence + 1)
      value = case operator
              when '|' then value | right
              when '&' then value & right
              when '==' then value == right ? 1 : 0
              when '<' then value < right ? 1 : 0
              when '>' then value > right ? 1 : 0
              when '<=' then value <= right ? 1 : 0
              when '>=' then value >= right ? 1 : 0
              when '+' then value + right
              when '-' then value - right
              when '*' then value * right
              else raise 'unsupported sp_inc'
              end
    end

    [value, index]
  end

  # send-ish instructions pop the block argument (if any), `argc` positional
  # arguments and the receiver, then push the return value. When an inline
  # block follows, its body is a separate iseq whose frame starts at zero.
  # The flags are scanned over the whole operand text: a keyword argument list
  # prints as `kw:[#<Symbol:0x...>]`, whose own `>` would cut a `<calldata!...>`
  # match short.
  def variadic_delta(opcode, operands)
    argc = operands[/\bargc:(\d+)/, 1].to_i
    block = operands.include?('BLOCKARG') || operands.include?('FORWARDING') ? 1 : 0
    return 1 - argc - block if opcode == 'invokeblock'

    1 - argc - 1 - block
  end

  def sendish?(opcode)
    %w[
      send opt_send_without_block invokesuper invokesuperforward invokeblock opt_duparray_send sendforward
    ].include?(opcode)
  end
end

# Command-line entry points for the YARV instruction check.
module YarvInsnsCLI
  module_function

  def main(argv)
    options = Options.new
    parser = option_parser(options)
    parser.parse!(argv)
    options.exit_after || run(options, argv, parser)
  end

  # Walks the CLI, returning an exit code or nil so main can fall through.
  def run(options, argv, parser)
    if options.self_test
      self_test(options.corpus)
    elsif options.table
      table(options)
    elsif options.save
      save(options, parser)
    elsif options.check
      check_baseline(options)
    else
      audit(options, argv)
    end
  end

  # Prints the instruction table as text or JSON.
  def table(options)
    table = load_table(options)
    return 2 unless table

    options.json ? puts(JSON.pretty_generate(table_document(table, options))) : print_table(table)
    0
  end

  def print_table(table)
    puts 'name                           pops                             pushes                   delta'
    table.keys.sort.each do |name|
      insn = table[name]
      delta = insn.variadic? ? insn.sp_inc : insn.static_delta
      puts format('%-30s %-32s %-24s %s', name, blank(insn.pops), blank(insn.pushes), delta || '-')
    end
  end

  def blank(value)
    value.to_s.empty? ? '-' : value
  end

  # Compares the parsed table with the committed baseline and reports any
  # instruction that was added, removed or changed.
  def check_baseline(options)
    unless File.file?(options.baseline)
      warn "yarv_insns: baseline not found at #{options.baseline}"
      return 2
    end
    table = load_table(options)
    return 2 unless table

    begin
      baseline = JSON.parse(File.read(options.baseline))
    rescue JSON::ParseException => error
      warn "yarv_insns: baseline is not valid JSON: #{error.message}"
      return 2
    end
    current = table_document(table, options)
    problems = baseline_problems(baseline, current)
    unless problems.empty?
      problems.each { |problem| warn "yarv_insns: #{problem}" }
      return 1
    end
    puts "yarv_insns: #{current['instructions'].size} instructions match #{options.baseline}"
    0
  end

  def baseline_problems(baseline, current)
    expected = baseline['instructions']
    return ['baseline has no instructions list'] unless expected.is_a?(Array)

    problems = []
    if baseline['corpus'] != current['corpus']
      problems << "baseline corpus is #{baseline['corpus']}, current is #{current['corpus']}"
    end
    expected_by_name = expected.to_h { |row| [row['name'], row] }
    current_by_name = current['instructions'].to_h { |row| [row['name'], row] }
    missing = expected_by_name.keys - current_by_name.keys
    added = current_by_name.keys - expected_by_name.keys
    problems << "instructions missing from insns.def: #{missing.sort.join(', ')}" unless missing.empty?
    problems << "instructions not in the baseline: #{added.sort.join(', ')}" unless added.empty?
    (expected_by_name.keys & current_by_name.keys).sort.each do |name|
      next if expected_by_name[name] == current_by_name[name]

      problems << "#{name} changed: #{expected_by_name[name]} -> #{current_by_name[name]}"
    end
    problems
  end

  def audit(options, argv)
    return check_saved_dump(options) if options.dump

    paths = argv.empty? ? default_paths : argv
    if paths.empty?
      warn 'yarv_insns: no input paths'
      return 2
    end
    table = load_table(options)
    return 2 unless table

    check = StackCheck.new(table)
    errors = []
    paths.each do |path|
      dump = dump_for(path)
      if dump.nil?
        errors << path
        next
      end
      check.check_dump(path, dump)
    rescue YarvInsns::OptionError => error
      warn "yarv_insns: #{error.message}"
      return 2
    end
    report(options, check)
    return 2 if !errors.empty? && check.candidates.empty?

    code = check.candidates.empty? ? 0 : 1
    options.json ? print_json(check) : print_text(check)
    code
  end

  # Checks a saved `ruby --dump=insns` transcript instead of running Ruby.
  def check_saved_dump(options)
    unless File.file?(options.dump)
      warn "yarv_insns: dump not found at #{options.dump}"
      return 2
    end
    table = load_table(options)
    return 2 unless table

    check = StackCheck.new(table).check_dump(options.dump, File.read(options.dump))
    report(options, check)
    options.json ? print_json(check) : print_text(check)
    check.candidates.empty? ? 0 : 1
  end

  def report(options, check)
    return if options.json

    warn "yarv_insns: #{check.files} files checked, #{check.candidates.size} candidates, " \
         "#{check.unknown.size} unknown opcodes"
  end

  def print_text(check)
    check.unknown.sort_by { |_name, count| -count }.each do |name, count|
      puts "unknown: #{name} x#{count}"
    end
    check.candidates.each do |candidate|
      puts "#{candidate.file}:#{candidate.line}: #{candidate.iseq}: #{candidate.message}"
    end
    puts 'No stack candidates.' if check.candidates.empty?
  end

  def print_json(check)
    document = {
      'version' => 1,
      'files' => check.files,
      'unknown' => check.unknown.sort.to_h,
      'candidates' => check.candidates.map do |candidate|
        {
          'file' => candidate.file, 'line' => candidate.line, 'iseq' => candidate.iseq,
          'opcode' => candidate.opcode, 'depth' => candidate.depth, 'message' => candidate.message
        }
      end
    }
    puts JSON.pretty_generate(document)
  end

  def default_paths
    (Dir.glob(File.join(CORPUS_RUBY, '**', '*.rb')) + Dir.glob(File.join(SAMPLES_RUBY, '**', '*.rb'))).sort
  end

  def dump_for(path)
    stdout, _stderr, status = Open3.capture3(RbConfig.ruby, '--disable-gems', '--dump=insns', path)
    return nil unless status.success?

    stdout
  rescue Errno::ENOENT
    nil
  end

  def save(options, _parser)
    table = load_table(options)
    return 2 unless table

    document = table_document(table, options)
    File.write(options.baseline, "#{JSON.pretty_generate(document)}\n")
    warn "yarv_insns: wrote #{options.baseline} for #{table.size} instructions"
    0
  end

  def load_table(options)
    YarvInsns.load(options.corpus)
  rescue YarvInsns::OptionError => error
    warn "yarv_insns: #{error.message}"
    nil
  end

  def table_document(table, options)
    {
      'schema_version' => 1,
      'source' => 'insns.def',
      'corpus' => File.basename(File.expand_path(options.corpus)),
      'instructions' => table.keys.sort.map { |name| table[name].to_h }
    }
  end

  def self_test(corpus)
    path = File.join(corpus, 'insns.def')
    unless File.file?(path)
      warn "yarv_insns self-test: insns.def not found under #{corpus}"
      return 2
    end
    source = File.read(path)
    problems = self_test_problems(source)
    problems.each { |problem| warn "yarv_insns self-test: #{problem}" }
    return 1 unless problems.empty?

    puts 'yarv_insns self-test: table count, substituted push, extra pop and stack edge cases caught'
    0
  end

  def self_test_problems(source)
    table = YarvInsns.parse(source)
    problems = []
    if table.size != YarvInsns.count(source)
      problems << "parsed #{table.size} instructions, insns.def has #{YarvInsns.count(source)}"
    end
    expanded = YarvInsns.expand_unified(table.dup)
    problems.concat(substituted_push_problems(expanded))
    problems.concat(extra_pop_problems(expanded))
    problems.concat(keyword_blockarg_problems(expanded))
    problems.concat(dead_after_leave_problems(expanded))
    problems.concat(variadic_prefix_problems(expanded))
    problems
  end

  def substituted_push_problems(table)
    swapped = YarvInsns.expand_unified(table.dup)
    original = swapped['opt_plus']
    swapped['opt_plus'] = YarvInstruction.new(
      original.name, original.operands, original.pops, 'VALUE val, VALUE val2', original.to_h
    )
    dump = "== disasm: #<ISeq:t@t.rb:1 (1,0)-(1,5)>\n" \
           "0000 putself\n0001 putobject 1\n" \
           "0003 opt_plus <calldata!mid:+, argc:1>\n0005 leave\n"
    check = StackCheck.new(swapped).check_dump('t.rb', dump)
    check.candidates.empty? ? ['substituted push was not caught'] : []
  end

  def extra_pop_problems(table)
    dump = "== disasm: #<ISeq:t@t.rb:1 (1,0)-(1,5)>\n0000 putobject 1\n0002 pop\n0003 pop\n0004 leave\n"
    check = StackCheck.new(table).check_dump('t.rb', dump)
    check.candidates.size == 1 ? [] : ['extra pop was not caught with one candidate']
  end

  # A keyword call prints its keyword list as `kw:[#<Symbol:0x...>]`; the `>`
  # inside must not hide the `BLOCKARG` flag that follows it.
  def keyword_blockarg_problems(table)
    dump = "== disasm: #<ISeq:t@t.rb:1 (1,0)-(1,5)>\n0000 putself\n0001 putobject 1\n" \
           "0003 getblockparamproxy b@0, 0\n0006 send <calldata!mid:g, argc:1, " \
           "kw:[#<Symbol:0x1>], ARGS_BLOCKARG|KWARG>, nil\n0009 leave\n"
    check = StackCheck.new(table).check_dump('t.rb', dump)
    check.candidates.empty? ? [] : ['keyword block argument was not subtracted']
  end

  # The compiler leaves a `putnil; leave` after an explicit `return`; a
  # straight-line walk must stop at the first `leave`.
  def dead_after_leave_problems(table)
    dump = "== disasm: #<ISeq:t@t.rb:1 (1,0)-(1,5)>\n0000 putobject 1\n0002 leave\n0003 putnil\n0004 leave\n"
    check = StackCheck.new(table).check_dump('t.rb', dump)
    check.candidates.empty? ? [] : ['dead code after leave was reported']
  end

  # `opt_case_dispatch` pops `..., VALUE key` and pushes nothing: its header
  # alone gives -2, while the declared `sp_inc` is -1.
  def variadic_prefix_problems(table)
    dump = "== disasm: #<ISeq:t@t.rb:1 (1,0)-(1,5)>\n0000 putobject 1\n0002 dup\n" \
           "0003 opt_case_dispatch <cdhash>, 7\n0006 leave\n"
    check = StackCheck.new(table).check_dump('t.rb', dump)
    check.candidates.empty? ? [] : ['variadic prefix instruction was miscounted']
  end
end

# CLI options.
class Options
  attr_accessor :json, :self_test, :save, :baseline, :corpus, :exit_after, :table, :check, :dump

  def initialize
    @json = false
    @self_test = false
    @save = false
    @table = false
    @check = false
    @dump = nil
    @baseline = DEFAULT_BASELINE
    @corpus = DEFAULT_CORPUS
    @exit_after = nil
  end
end

def option_parser(options)
  OptionParser.new do |parser|
    parser.banner = 'Usage: ruby scripts/yarv_insns.rb [--json] [--table | --save | --check | --self-test] ' \
                    '[--dump FILE] [--corpus DIR] [PATH...]'
    parser.on('--json') { options.json = true }
    parser.on('--table') { options.table = true }
    parser.on('--save') { options.save = true }
    parser.on('--check') { options.check = true }
    parser.on('--dump FILE') { |value| options.dump = value }
    parser.on('--self-test') { options.self_test = true }
    parser.on('--baseline PATH') { |value| options.baseline = value }
    parser.on('--corpus DIR') { |value| options.corpus = value }
    parser.on('-h', '--help') do
      puts parser
      options.exit_after = 0
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    exit YarvInsnsCLI.main(ARGV)
  rescue OptionParser::ParseError => error
    warn "yarv_insns: #{error.message}"
    exit 2
  end
end
