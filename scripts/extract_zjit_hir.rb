#!/usr/bin/env ruby
# frozen_string_literal: true

# Extracts ZJIT HIR blocks from a stream interleaved with test-runner output.
# `ruby --zjit --zjit-dump-hir` writes HIR to stdout, so suite output lands in
# the same stream. Kept lines must keep the dump's `fn` / `bb` framing and
# instruction grammar, so a stray indented test line or a format change is
# reported instead of being passed to zjit-audit silently.

require 'English'
require 'rbconfig'
require 'tmpdir'

USAGE = <<~TEXT
  Usage: ruby scripts/extract_zjit_hir.rb RAW [--out FILE] [--self-test]
         ruby scripts/extract_zjit_hir.rb - < RAW

  Reads a raw --zjit-dump-hir capture (or stdin), keeps only HIR function
  blocks, writes the cleaned dump to stdout or --out, and prints the function
  count plus the number of foreign lines to stderr. Exits 2 on malformed
  framing (an instruction outside a block, a block outside a function) or when
  the input has no HIR functions.
TEXT

MARKER = 'Optimized HIR:'
FUNCTION_HEADER = /^fn /
BLOCK_HEADER = /^bb\d+[:(]/
BLOCK_CLOSE = /^\}$/
INSTRUCTION_LINE = /^  (?:v\d+(?::\S+)? = )?[A-Z][A-Za-z0-9_]*\b/

# Raised when kept lines do not form complete function/block framing.
class MalformedHir < StandardError; end

def main(argv)
  if argv.include?('-h') || argv.include?('--help')
    puts USAGE
    return 0
  end
  return self_check if argv.include?('--self-test')

  out = nil
  paths = []
  index = 0
  while index < argv.size
    arg = argv[index]
    if arg == '--out'
      out = argv[index + 1]
      raise '--out requires a path' unless out

      index += 2
    elsif arg.start_with?('-') && arg != '-'
      raise "unknown option #{arg}"
    else
      paths << arg
      index += 1
    end
  end
  raise 'expected one raw dump path or -' unless paths.size == 1

  text = paths[0] == '-' ? $stdin.read : File.read(paths[0])
  cleaned, foreign, functions = extract(text)
  raise "no HIR functions in #{paths[0]}" if functions.zero?

  if out
    File.write(out, cleaned)
  else
    print cleaned
  end
  warn "zjit_extract: #{functions} functions, #{foreign} foreign lines"
  0
rescue StandardError => error
  warn "zjit_extract: #{error.message}"
  2
end

def self_check
  raw = <<~TEXT
    ...Finished in 0.01sOptimized HIR:
    fn <main>@sample.rb:1
    bb0():
      v0:Fixnum = Const Value(1)
      Return v0
    bb1():
      Return v0
    Optimized HIR:
    fn foo@sample.rb:4
    bb0():
      v1:StringExact = Const Value("x")
      Return v1
    ...
    3 runs, 3 assertions, 0 failures
  TEXT
  cleaned, foreign, functions = extract(raw)
  raise "expected 2 functions, got #{functions}" unless functions == 2
  raise "foreign count should be 3, got #{foreign}" unless foreign == 3
  raise 'cleaned dump should start with Optimized HIR:' unless cleaned.start_with?('Optimized HIR:')

  broken = "Optimized HIR:\nfn f@x.rb:1\n  Return v0\n"
  begin
    extract(broken)
    raise 'instruction without a block was accepted'
  rescue MalformedHir
    nil
  end

  Dir.mktmpdir do |dir|
    raw_path = File.join(dir, 'raw.txt')
    out_path = File.join(dir, 'out.hir')
    File.write(raw_path, raw)
    system(RbConfig.ruby, __FILE__, raw_path, '--out', out_path, out: File::NULL, err: File::NULL)
    raise 'CLI exit nonzero' unless $CHILD_STATUS.success?
    raise 'CLI output mismatch' unless File.read(out_path) == cleaned
  end
  puts 'zjit_extract self-test: interleaved HIR separated, framing checked and foreign lines counted'
  0
end

# Splits the raw stream into HIR and non-HIR lines and checks the framing: every
# instruction must sit inside a `bb` block and every `fn` must have at least one
# block, so a format change or a stray indented test line is reported instead of
# silently kept. Blocks end at the next `bb`, `fn` or marker; a `}` also closes.
def extract(text)
  kept = []
  foreign = 0
  in_function = false
  block_seen = false
  in_block = false
  text.each_line do |raw|
    line = raw.chomp
    index = line.index(MARKER)
    if index
      raise MalformedHir, 'function without a block' if in_function && !block_seen

      foreign += 1 unless line[0...index].strip.empty?
      kept << MARKER
      in_function = false
      in_block = false
      line = line[(index + MARKER.size)..]
      next if line.empty?
    end
    if FUNCTION_HEADER.match?(line)
      raise MalformedHir, 'function without a block' if in_function && !block_seen

      in_function = true
      block_seen = false
      in_block = false
      kept << line
    elsif BLOCK_HEADER.match?(line)
      raise MalformedHir, "block outside a function: #{line}" unless in_function

      in_block = true
      block_seen = true
      kept << line
    elsif BLOCK_CLOSE.match?(line)
      raise MalformedHir, "closing brace outside a block: #{line}" unless in_block

      in_block = false
      kept << line
    elsif INSTRUCTION_LINE.match?(line)
      raise MalformedHir, "instruction outside a block: #{line}" unless in_block

      kept << line
    else
      foreign += 1
    end
  end
  raise MalformedHir, 'function without a block' if in_function && !block_seen

  [kept.join("\n") + (kept.empty? ? '' : "\n"), foreign, kept.count { |line| line.start_with?(MARKER) }]
end

exit main(ARGV) if $PROGRAM_NAME == __FILE__
