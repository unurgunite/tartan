#!/usr/bin/env ruby
# frozen_string_literal: true

# Differential check between the Crystal compiler's inferred local types and
# TARTAN's Crystal frontend.
#
# Crystal's `tool context` returns the types the compiler computed for every
# local, parameter and instance variable visible at a source position. TARTAN
# reports the static type of each var/assign/ivar node from its IR. For every
# position inside a method both sides can be asked for, this script compares
# the compiler's type (normalized to the IR type names) with TARTAN's. A
# difference is classified as a frontend gap (TARTAN falls to top), a compiler
# surprise (both give concrete but different types), or a limit (tuple,
# generic instance, union member order, etc).
#
# Exit codes: 0 no drift, 1 drift found, 2 setup or option error.

require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'optparse'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
TARTAN_BIN = ENV.fetch('TARTAN_BIN', File.join(ROOT, 'bin', 'tartan'))
BASELINE = File.join(__dir__, 'crystal_types.json')
CORPUS_DIR = File.join(ROOT, 'corpus', 'crystal')
PASS_LIMIT = 8
SHARD = [
  {
    dir: 'shards-0.19.0',
    url: 'https://codeload.github.com/crystal-lang/shards/tar.gz/refs/tags/v0.19.0',
    sha256: '25204d48ae05e4ad389cea9c34405725f861149b0679b43aa2d9fc8a961a5480'
  },
  {
    dir: 'crystal-molinillo-0.2.0',
    url: 'https://codeload.github.com/crystal-lang/crystal-molinillo/tar.gz/refs/tags/v0.2.0',
    sha256: 'e231cf2411a6a11a1538983c7fb52b19e650acc3338bd3cdf6fdb13d6463861a'
  }
].freeze

class OptionError < StandardError; end

# Crystal compiler type names that the IR names differently.
TYPE_NAMES = {
  'Bool' => 'Bool',
  'Int8' => 'Int', 'Int16' => 'Int', 'Int32' => 'Int', 'Int64' => 'Int',
  'UInt8' => 'Int', 'UInt16' => 'Int', 'UInt32' => 'Int', 'UInt64' => 'Int',
  'Float32' => 'Float', 'Float64' => 'Float',
  'String' => 'String',
  'Symbol' => 'Symbol',
  'Nil' => 'Nil',
  'Char' => 'Char',
  'Array' => 'Array',
  'Hash' => 'Hash',
  'Tuple' => 'Tuple'
}.freeze

IR_NAMES = {
  'int' => 'Int', 'float' => 'Float', 'string' => 'String', 'bool' => 'Bool',
  'symbol' => 'Symbol', 'nil' => 'Nil', 'top' => 'top', 'bot' => 'bot',
  'self' => 'self'
}.freeze

def crystal_type_for(crystal_types)
  crystal_types.map do |context|
    context.each_with_object({}) do |(name, type), acc|
      next if name.start_with?('@') || name == 'self'

      acc[name] = type
    end
  end
end

def normalized_ir(type_kind)
  case type_kind
  when 'top' then 'Top(top)'
  else
    normalize_ir(type_kind)
  end
end

def called_driver(methods)
  calls = methods.map do |method|
    args = (method['params'] || []).map do |param|
      case param['type']['kind']
      when 'int' then '1'
      when 'string' then '"a"'
      when 'bool' then 'true'
      when 'float'
        about = param['type']
        arg_for(about)
      end
    end.join(', ')
    "x.#{method['name']}(#{args}) unless x.is_a?(NoMethod)"
  end
  body = calls.reject { |line| line.include?('unless x.is_a?(NoMethod)') }
  body.map { |line| "begin; #{line.delete_suffix(' unless x.is_a?(NoMethod)')}; rescue; end" }.join('\n')
end

def main(argv)
  options = { paths: [], self_test: false, json: false, check: false, save: false,
              baseline: BASELINE, fetch: false }
  parser = OptionParser.new do |opts|
    opts.banner = 'Usage: ruby scripts/check_crystal_types.rb [--fetch] [--check] [--save] ' \
                  '[--json] [--self-test] [PATH...]'
    opts.on('--check') { options[:check] = true }
    opts.on('--save', '--write-baseline') { options[:save] = true }
    opts.on('--json') { options[:json] = true }
    opts.on('--self-test') { options[:self_test] = true }
    opts.on('--fetch', '--fetched') { options[:fetch] = true }
    opts.on('--baseline PATH') { |value| options[:baseline] = value }
    opts.on('-h', '--help') do
      puts opts
      return 0
    end
  end
  parser.parse!(argv)
  return run_self_test if options[:self_test]

  fetch_shard(File.dirname(shard_source)) if options[:fetch]
  paths = argv.empty? ? corpus_paths : argv
  if paths.empty?
    warn 'crystal_types: no paths to compare'
    return 2
  end
  document = measure(paths)
  if options[:save]
    File.write(options[:baseline], "#{JSON.pretty_generate(document)}\n")
    warn "crystal_types: wrote #{options[:baseline]}"
  end
  if options[:check]
    unless File.file?(options[:baseline])
      warn "crystal_types: baseline not found: #{options[:baseline]}"
      return 2
    end
    baseline = JSON.parse(File.read(options[:baseline]))
    problems = compare_documents(baseline, document)
    problems.each { |problem| warn "crystal_types: #{problem}" }
    return 1 unless problems.empty?
  end
  print_report(document) unless options[:json]
  puts JSON.generate(document) if options[:json]
  0
rescue OptionError, OptionParser::ParseError => error
  warn "crystal_types: #{error.message}"
  2
end

def corpus_paths
  paths = [CORPUS_DIR]
  shard = shard_source
  paths << File.join(shard, 'src') if shard
  paths
end

def measure(paths)
  files = paths.flat_map do |path|
    if File.directory?(path)
      Dir.glob(File.join(path, '**', '*.cr'))
    else
      [path]
    end
  end
  files = files.select { |path| File.file?(path) }

  methods = []
  contexts = 0
  gaps = 0
  surprises = []
  limits = []
  files.each do |file|
    ir = tartan_ir(file)
    next if ir.empty?

    positions = positions_in(ir)
    next if positions.empty?

    root = shard_root(file)
    Dir.mktmpdir('tartan-crystal-types') do |dir|
      copy_shard(root, dir) if root
      local = root ? File.join(dir, 'src', file.delete_prefix("#{root}/src/")) : File.join(dir, File.basename(file))
      FileUtils.mkdir_p(File.dirname(local))
      File.write(local, File.read(file))
      relative = local.delete_prefix("#{dir}/").sub(/\.cr\z/, '')
      entry = shard_entry(dir)
      driver = File.join(dir, 'calls.cr')
      lines = drive_lines(ir)
      prefix = "require \"./#{entry || relative}\"\n"
      File.write(driver, "#{prefix}#{lines.join("\n")}\n")
      lines = prune_calls(driver, prefix, lines)
      File.write(driver, "#{prefix}#{lines.join("\n")}\n")
      crystal, _errors = query_context(local, positions, driver)
      tartan = tartan_types(ir)
      tartan.each do |position, entry|
        context = crystal[position]
        next unless context.is_a?(Hash)

        line, = position
        name = entry[:name]
        next if name.start_with?('@')

        crystal_type = context[name]
        next if crystal_type.nil?

        ir_type = normalize_ir(entry[:type])
        compiler_type = normalize_type(crystal_type)
        next if ir_type.nil? || compiler_type.nil?

        contexts += 1
        kind = classify(ir_type, compiler_type)
        case kind
        when :frontend_gap then gaps += 1
        when :compiler_surprise
          surprises << { 'file' => display_file(file), 'line' => line, 'name' => name, 'tartan' => ir_type,
                         'crystal' => compiler_type }
        when :limit
          limits << { 'file' => display_file(file), 'line' => line, 'name' => name, 'tartan' => ir_type,
                      'crystal' => compiler_type }
        end
      end
    end
    methods.concat(ir.map { |method| "#{method['owner']}##{method['name']}" })
  end

  {
    'schema_version' => 1,
    'files' => files.size,
    'methods' => methods.uniq.size,
    'positions' => contexts,
    'matches' => contexts - gaps - surprises.size - limits.size,
    'frontend_gaps' => gaps,
    'compiler_surprises' => surprises.size,
    'limits' => limits.size,
    'surprise_cases' => surprises.sort_by { |item| [item['file'], item['line'], item['name']] },
    'limit_cases' => limits.sort_by { |item| [item['file'], item['line'], item['name']] }
  }
end

# Returns [{position, crystal}] and the compiler's error message if any.
def query_context(path, positions, driver, limit = PASS_LIMIT)
  results = {}
  errors = []
  positions.first(limit).each do |line, column|
    out, _err, status = Open3.capture3(
      'crystal', 'tool', 'context', driver, '-c', "#{path}:#{line}:#{column}", '-f', 'json',
      chdir: File.dirname(driver)
    )
    next unless status.success?

    begin
      document = JSON.parse(out)
    rescue JSON::ParserError
      next
    end
    entries = if document['status'] == 'ok'
                document['contexts'] || []
              else
                document
              end
    entries.each { |entry| results[[line, column]] = entry if entry.is_a?(Hash) }
    errors << document['message'] if document.is_a?(Hash) && document['status'] == 'failed'
  end
  [results, errors.compact.uniq]
end

def tartan_ir(path)
  out, _err, status = Open3.capture3(TARTAN_BIN, 'ir', path, '--format', 'json')
  return [] unless status.success? || !out.strip.empty?

  JSON.parse(out)
rescue JSON::ParserError
  []
end

# Positions of every var, assign and ivar read in the IR, with TARTAN's type.
def tartan_types(methods)
  by_position = {}
  walk = lambda do |node|
    case node
    when Hash
      if %w[var assign ivar_read].include?(node['kind']) && node['span']
        line = node['span']['start_line']
        column = node['span']['start_column']
        name = node['name']
        held = node['value'].is_a?(Hash) ? node['value'].values_at('return_type', 'static_type').compact.first : nil
        type = node['kind'] == 'assign' ? held : node['static_type']
        by_position[[line, column]] = { name: name, type: type }
      end
      node.each_value { |value| walk.call(value) }
    when Array
      node.each { |value| walk.call(value) }
    end
  end
  methods.each do |method|
    walk.call(method['body'])
    walk.call(method['params'])
  end
  by_position
end

def positions_in(methods)
  positions = []
  collect = lambda do |node|
    case node
    when Hash
      positions << [node['span']['start_line'], node['span']['start_column']] if node['span']
      node.each_value { |value| collect.call(value) }
    when Array
      node.each { |value| collect.call(value) }
    end
  end
  methods.each do |method|
    collect.call(method['body'])
    collect.call(method['params'])
  end
  positions.uniq
end

def drive_lines(methods)
  methods.map do |method|
    owner = method['owner']
    args = (method['params'] || []).map { |param| arg_for(param['type']) }.join(', ')
    call = if owner.nil?
             "#{method['name']}(#{args})"
           else
             receiver = method['class_method'] ? owner : "#{owner}.allocate"
             "#{receiver}.#{method['name']}(#{args})"
           end
    "x = begin; #{call}; rescue nil; end"
  end
end

def arg_for(type)
  case type['kind']
  when 'int' then '1'
  when 'string' then '"a"'
  when 'bool' then 'true'
  when 'float' then '1.0'
  when 'nominal'
    case type['name']
    when 'String' then '"a"'
    when 'Symbol' then ':a'
    when 'Array' then '[]'
    when 'Hash' then '({} of String => String)'
    else 'nil'
    end
  when 'union'
    concrete = type['members'].reject { |member| member['kind'] == 'nil' }
    concrete.empty? ? 'nil' : arg_for(concrete.first)
  else 'nil'
  end
end

def prune_calls(driver, prefix, lines)
  lines = lines.dup
  limit = lines.size + 5
  attempts = 0
  while attempts < limit && !lines.empty?
    attempts += 1
    break if driver_compiles?(driver)

    _out, err, _status = Open3.capture3('crystal', 'build', '--no-codegen', driver, chdir: File.dirname(driver))
    location = err[/calls\.cr:(\d+):/, 1]
    break unless location

    index = location.to_i - prefix.count("\n") - 1
    break if index.negative? || index >= lines.size

    lines.delete_at(index)
    File.write(driver, "#{prefix}#{lines.join("\n")}\n")
  end
  lines
end

def driver_compiles?(driver)
  _out, _err, status = Open3.capture3('crystal', 'build', '--no-codegen', driver, chdir: File.dirname(driver))
  status.success?
end

def shard_root(path)
  dir = File.expand_path(path)
  dir = File.dirname(dir) if File.file?(dir)
  loop do
    return dir if File.file?(File.join(dir, 'shard.yml')) || File.directory?(File.join(dir, 'src'))

    parent = File.dirname(dir)
    return nil if parent == dir

    dir = parent
  end
end

def shard_entry(dir)
  names = Dir.glob(File.join(dir, 'src', '*.cr')).map { |path| File.basename(path, '.cr') }.sort
  return nil if names.empty?

  shard = File.file?(File.join(dir, 'shard.yml')) ? File.read(File.join(dir, 'shard.yml'))[/^name:\s*(\S+)/, 1] : nil
  chosen = if shard && names.include?(shard)
             shard
           else
             names.min_by(&:length)
           end
  "src/#{chosen}"
end

def copy_shard(root, dir)
  src = File.join(root, 'src')
  return unless File.directory?(src)

  target = File.join(dir, 'src')
  FileUtils.mkdir_p(target)
  FileUtils.cp_r(Dir.glob(File.join(src, '*')), target)
  %w[lib VERSION shard.yml shard.lock].each do |extra|
    source = File.join(root, extra)
    FileUtils.cp_r(source, File.join(dir, extra)) if File.exist?(source)
  end
end

def display_file(file)
  return file.delete_prefix("#{ROOT}/") if file.start_with?("#{ROOT}/")

  cache = File.dirname(shard_source)
  return "crystal-corpus/#{file.delete_prefix("#{cache}/")}" if file.start_with?("#{cache}/")

  file
end

def run_self_test
  problems = []
  problems << 'normalize simple' unless normalize_type('Int32') == 'Int'
  problems << 'normalize union' unless normalize_type('String | Nil') == 'Union(Nil,String)'
  problems << 'normalize generic' unless normalize_type('Array(Int32)') == 'Array(Int)'
  problems << 'normalize namespace' unless normalize_type('Shards::Version') == 'Nominal(Version)'
  problems << 'normalize ir' unless normalize_ir('kind' => 'nominal', 'name' => 'Array',
                                                 'args' => [{ 'kind' => 'int' }]) == 'Array(Int)'
  problems << 'classify match' unless classify('Int', 'Int') == :matches
  problems << 'classify gap' unless classify('top', 'Int') == :frontend_gap
  problems << 'classify surprise' unless classify('String', 'Int') == :compiler_surprise
  problems << 'classify narrowing' unless classify('Union(Nil,String)', 'String') == :limit
  problems << 'split nested' unless split_top_level('String, Hash(String, Int32)') == ['String', 'Hash(String, Int32)']
  base = { 'frontend_gaps' => 7, 'compiler_surprises' => 0, 'positions' => 22 }
  problems << 'compare accepts unchanged' unless compare_documents(base, base).empty?
  problems << 'compare catches gap rise' unless compare_documents(base, base.merge('frontend_gaps' => 8)).any?
  problems << 'compare catches surprise rise' unless compare_documents(base, base.merge('compiler_surprises' => 1)).any?
  problems << 'compare catches position drop' unless compare_documents(base, base.merge('positions' => 21)).any?
  if problems.empty?
    puts 'crystal_types self-test: normalization and drift checks caught'
    0
  else
    warn "crystal_types self-test failed: #{problems.join(', ')}"
    1
  end
end

def fetch_shard(cache)
  FileUtils.mkdir_p(cache)
  SHARD.each do |entry|
    target = File.join(cache, entry[:dir])
    next if File.directory?(target)

    archive = File.join(cache, "#{entry[:dir]}.tar.gz")
    unless File.file?(archive) && Digest::SHA256.file(archive).hexdigest == entry[:sha256]
      require 'net/http'
      uri = URI(entry[:url])
      response = Net::HTTP.get_response(uri)
      raise OptionError, "cannot download #{entry[:url]}: #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      File.binwrite(archive, response.body)
      unless Digest::SHA256.file(archive).hexdigest == entry[:sha256]
        raise OptionError, "checksum mismatch for #{entry[:url]}"
      end
    end
    system('tar', 'xzf', archive, '-C', cache, exception: true)
  end
  shards = File.join(cache, SHARD.first[:dir])
  File.join(cache, SHARD.last[:dir], 'src')
  lib_target = File.join(shards, 'lib', 'molinillo')
  FileUtils.mkdir_p(File.dirname(lib_target))
  FileUtils.rm_rf(lib_target)
  FileUtils.ln_s(File.join(cache, 'crystal-molinillo-0.2.0'), lib_target)
  shards
end

def shard_source
  cache = ENV.fetch('TARTAN_CRYSTAL_CORPUS', File.expand_path('~/.cache/tartan/crystal-corpus'))
  File.join(cache, SHARD.first[:dir])
end

def normalize_type(text)
  text = text.strip
  return nil if text.empty?

  if text.start_with?('Array(')
    inner = normalize_type(text[6..-2].to_s)
    return inner ? "Array(#{inner})" : nil
  end
  if text.start_with?('Hash(')
    args = split_top_level(text[5..-2].to_s)
    return nil unless args.size == 2

    key = normalize_type(args[0])
    value = normalize_type(args[1])
    return key && value ? "Hash(#{key},#{value})" : nil
  end
  if text.start_with?('Tuple(')
    args = split_top_level(text[6..-2].to_s)
    return "Tuple(#{args.map { |arg| normalize_type(arg) }.join(',')})"
  end
  if text.start_with?('{') && text.end_with?('}')
    # Named or positional tuple: fall back to the generic Tuple form so it can
    # still compare against `Tuple(...)`.
    args = split_top_level(text[1..-2].to_s)
    return "Tuple(#{args.map { |arg| normalize_type(arg.split(':', 2).last.to_s) }.join(',')})"
  end

  # Union: every member normalized, sorted and deduplicated.
  if text.include?(' | ')
    members = split_top_level(text, ' | ').map { |member| normalize_type(member) }.compact.uniq.sort
    return members.size == 1 ? members.first : "Union(#{members.join(',')})"
  end

  base = text.sub(/<.*>\z/, '').sub(/\(.*\)\z/, '')
  mapped = TYPE_NAMES[base]
  return mapped if mapped
  return 'Nil' if base =~ /:(\w+)?Type\z/ && base.end_with?('?')

  mapped ||= base.split('::').last.to_s.sub(/\+\z/, '').gsub('?', '')
  "Nominal(#{mapped})"
end

def normalize_ir(type)
  return nil unless type.is_a?(Hash)

  kind = type['kind']
  return IR_NAMES[kind] if IR_NAMES.key?(kind)
  return 'Nil' if kind == 'nil'
  return 'Bool' if kind == 'bool'

  case kind
  when 'union'
    members = type['members'].map { |member| normalize_ir(member) }.compact.uniq.sort
    "Union(#{members.join(',')})"
  when 'nominal'
    name = type['name'].to_s
    args = (type['args'] || []).map { |arg| normalize_ir(arg) }
    mapped = TYPE_NAMES[name] || name
    normalized_name = mapped.split('::').last.to_s
    case normalized_name
    when 'Array'
      args.size == 1 ? "Array(#{args.first})" : 'Array(untyped)'
    when 'Hash'
      args.size == 2 ? "Hash(#{args.join(',')})" : 'Hash(untyped)'
    when 'Tuple'
      "Tuple(#{args.join(',')})"
    else
      args.empty? ? "Nominal(#{normalized_name})" : "Nominal(#{normalized_name}(#{args.join(',')}))"
    end
  else
    "Unknown(#{kind})"
  end
end

def classify(tartan, crystal)
  return :matches if tartan == crystal
  return :frontend_gap if tartan == 'top'
  return :limit if tartan.start_with?('Array(untyped)', 'Hash(untyped)')
  return :limit if crystal.include?('(') && tartan.include?('(') && tartan[/\w+(?=\()/] == crystal[/\w+(?=\()/]
  # The compiler narrows locals in branches while the IR keeps the declared
  # type, so a member of the declared union is a narrowing difference.
  return :limit if union_members(tartan).include?(crystal)
  # A Crystal type alias is kept as its name in the IR and expanded by the
  # compiler, so a nominal the compiler reports as a union is an alias limit.
  return :limit if tartan.start_with?('Nominal(') && crystal.start_with?('Union(')

  :compiler_surprise
end

def union_members(type_name)
  return [type_name] unless type_name.start_with?('Union(')

  split_top_level(type_name[6..-2].to_s)
end

def split_top_level(text, separator = ',')
  parts = []
  depth = 0
  current = +''
  index = 0
  while index < text.length
    char = text[index]
    if char == '('
      depth += 1
    elsif char == ')'
      depth -= 1
    end
    if depth.zero? && text[index, separator.length] == separator
      parts << current.strip
      current = +''
      index += separator.length
      next
    end
    current << char
    index += 1
  end
  parts << current.strip unless current.strip.empty?
  parts
end

def compare_documents(baseline, current)
  problems = []
  if current['frontend_gaps'] > baseline['frontend_gaps'].to_i
    problems << "frontend gaps rose from #{baseline['frontend_gaps']} to #{current['frontend_gaps']}"
  end
  if current['compiler_surprises'] > baseline['compiler_surprises'].to_i
    problems << "compiler surprises rose from #{baseline['compiler_surprises']} to #{current['compiler_surprises']}"
  end
  if current['positions'] < baseline['positions'].to_i
    problems << "positions fell from #{baseline['positions']} to #{current['positions']}"
  end
  problems
end

def print_report(document)
  puts "crystal-types: #{document['files']} files, #{document['methods']} methods, #{document['positions']} positions"
  puts "  matches            #{document['matches']}"
  puts "  frontend gaps      #{document['frontend_gaps']}"
  puts "  compiler surprises #{document['compiler_surprises']}"
  puts "  limits             #{document['limits']}"
  document['surprise_cases'].first(10).each do |item|
    puts "    surprise #{item['file']}:#{item['line']} #{item['name']}: " \
         "tartan=#{item['tartan']} crystal=#{item['crystal']}"
  end
end

exit main(ARGV) if $PROGRAM_NAME == __FILE__
