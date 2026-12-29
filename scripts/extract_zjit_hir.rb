#!/usr/bin/env ruby
# frozen_string_literal: true

# Extracts ZJIT HIR blocks from a stream interleaved with test-runner output.
# `ruby --zjit --zjit-dump-hir` writes HIR to stdout, so suite output lands in
# the same stream. The accepted HIR lines are exactly the ones zjit-audit parses.

require 'English'
require 'rbconfig'
require 'tmpdir'

USAGE = <<~TEXT
  Usage: ruby scripts/extract_zjit_hir.rb RAW [--out FILE] [--self-test]
         ruby scripts/extract_zjit_hir.rb - < RAW

  Reads a raw --zjit-dump-hir capture (or stdin), keeps only HIR function
  blocks, writes the cleaned dump to stdout or --out, and prints the function
  count plus the number of foreign lines to stderr. Exits 1 when the input has
  no HIR functions.
TEXT

HIR_LINE = /^(?:fn\s|bb\d|  |\})/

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
    bb0:
      v0:Fixnum = Const Value(1)
      Return v0
    Optimized HIR:
    fn foo@sample.rb:4
    bb0:
      v1:StringExact = Const Value("x")
      Return v1
    ...
    3 runs, 3 assertions, 0 failures
  TEXT
  cleaned, foreign, functions = extract(raw)
  raise "expected 2 functions, got #{functions}" unless functions == 2
  raise "foreign count should be 2, got #{foreign}" unless foreign == 2
  raise 'cleaned dump should start with Optimized HIR:' unless cleaned.start_with?('Optimized HIR:')

  Dir.mktmpdir do |dir|
    raw_path = File.join(dir, 'raw.txt')
    out_path = File.join(dir, 'out.hir')
    File.write(raw_path, raw)
    system(RbConfig.ruby, __FILE__, raw_path, '--out', out_path, out: File::NULL, err: File::NULL)
    raise 'CLI exit nonzero' unless $CHILD_STATUS.success?
    raise 'CLI output mismatch' unless File.read(out_path) == cleaned
  end
  puts 'zjit_extract self-test: interleaved HIR separated, foreign lines counted and output written'
  0
end

# Splits the raw stream into HIR and non-HIR lines. A line such as
# "Finished in ...Optimized HIR:" starts a block after the marker, so the
# marker itself is cut and the remainder is considered as HIR.
def extract(text)
  kept = []
  foreign = 0
  current = nil
  text.each_line do |raw|
    line = raw.chomp
    if (index = line.index('Optimized HIR:'))
      line = line[(index + 'Optimized HIR:'.size)..]
      kept << 'Optimized HIR:'
      current = line
      next if line.empty?
    elsif line.empty? && current
      line = current
    end
    current = nil
    if HIR_LINE.match?(line)
      kept << line
    else
      foreign += 1
    end
  end
  [kept.join("\n") + (kept.empty? ? '' : "\n"), foreign, kept.count { |line| line.start_with?('Optimized HIR:') }]
end

exit main(ARGV) if $PROGRAM_NAME == __FILE__
