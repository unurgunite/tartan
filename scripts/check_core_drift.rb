#!/usr/bin/env ruby
# frozen_string_literal: true

# Compares the RBS 4.3.0 core signatures with what CRuby actually returns.
#
# Converts the pinned rbs gem's core directory with `tartan declarations`,
# drives each converted signature with deterministic representative receivers
# and arguments in a child Ruby process, and classifies every observed return
# class against the declared return type as ok, documented (an existing entry in
# contracts/ruby/overrides.json), limitation (alias, generic, namespace,
# nilability) or drift (a new mismatch with a repro command).
#
# Exit codes: 0 no new drift, 1 baseline violation, 2 setup or option error.

require 'digest'
require 'fileutils'
require 'json'
require 'net/http'
require 'open3'
require 'rbconfig'
require 'stringio'
require 'timeout'
require 'tmpdir'
require 'uri'
require 'rubygems/package'

ROOT = File.expand_path('..', __dir__)
TARTAN_BIN = ENV['TARTAN_BIN'] || File.join(ROOT, 'bin', 'tartan')
GEM_CACHE = ENV['TARTAN_GEM_CACHE'] || File.join(Dir.home || Dir.tmpdir, '.cache', 'tartan', 'gems')
RBS_GEM = {
  name: 'rbs',
  version: '4.3.0',
  sha256: 'b8d2b93b10b13599251ffc47545773b10856ca42be83b1339c743e28ed4c9ee0'
}.freeze
BASELINE = File.expand_path('core_drift.json', __dir__)
OVERRIDES = File.join(ROOT, 'contracts', 'ruby', 'overrides.json')
PROBE_FILE = 'core_drift_probe.txt'

# Signatures whose representative call would mutate the interpreter or the
# filesystem outside the throwaway working directory are not driven.
SKIP_METHODS = %w[
  exit exit! abort system exec spawn fork sleep loop gets readline readlines trap kill
  at_exit daemon setsid setrlimit setpgid require require_relative load autoload eval
  instance_eval instance_exec binding class_eval module_eval class_exec module_exec
  define_method remove_method undef_method alias_method send public_send __send__
  method instance_methods methods singleton_methods private_methods protected_methods
  public_methods constants instance_variables instance_variable_get instance_variable_set
  remove_instance_variable set_trace_func trace_var untrace_var catch throw rand srand
  global_variables local_variables caller caller_locations backtrace backtrace_locations
  initialize initialize_copy initialize_clone initialize_dup
  pop deq shift wait join lock unlock sleep synchronize signal broadcast
  receive stop select
  chmod chown truncate flock fchmod fchown ftruncate lchmod lchown utime utimensat lutime
  write syswrite pwrite printf puts print putc binmode set_encoding reopen
  close close_read close_write flush fsync fdatasync ioctl fcntl advise
  each_byte each_char each_codepoint each_line
].freeze

# Module methods on Gem/Process/GC/RubyVM that write files, spawn processes or
# mutate global gem state are skipped; the rest stay in the comparison.
SKIP_CLASS_METHODS = {
  'Gem' => %w[
    install uninstall update fetch download load_plugins load_env_plugins
    register_default_spec clear_default_specs ensure_default_gem_subdirectories
    ensure_gem_subdirectories clear_paths use_paths use_gemdeps set_home set_path
    set_paths finish_resolve refresh add_to_load_path activate_bin_path bin_path
    deflate bindir plugins_dir
  ],
  'Process' => %w[spawn fork exec kill daemon setsid setrlimit setpgid setuid setgid
                  seteuid setegid setreuid setregid setresuid setresgid initgroups
                  chroot chdir],
  'Dir' => %w[chdir mkdir rmdir delete unlink],
  'File' => %w[chmod chown lchmod lchown delete unlink rename symlink link truncate
               utime umask],
  'GC' => %w[compact compact!],
  'IO' => %w[read readlines write binwrite binread foreach pipe popen sysopen]
}.freeze

RECEIVERS = {
  'Integer' => [['int', 0], ['int', 1], ['int', -1]],
  'Float' => [['float', 0.0], ['float', 1.0], ['float', -1.0]],
  'String' => [['string', ''], ['string', 'a'], ['string', 'abc']],
  'Symbol' => [%w[symbol a], %w[symbol b]],
  'NilClass' => [['nil', nil]],
  'TrueClass' => [['true', nil]],
  'FalseClass' => [['false', nil]],
  'Array' => [['array', []], ['array', [1]], ['array', [1, 2]]],
  'Hash' => [['hash', {}], ['hash', { 'a' => 1 }]],
  'Numeric' => [['int', 1], ['float', 1.5]],
  'Complex' => [['complex', [1, 0]], ['complex', [1, 1]]],
  'Rational' => [['rational', [1, 2]]],
  'Regexp' => [%w[regexp a]],
  'Range' => [['range', [1, 3]]],
  'Time' => [['time', 0]],
  'Pathname' => [['pathname', PROBE_FILE]],
  'Encoding' => [%w[encoding UTF-8]],
  'Set' => [['set', [1, 2]]],
  'MatchData' => [['matchdata', %w[abc b]]],
  'Proc' => [['proc', nil]],
  'Method' => [['method', %w[a length]]],
  'UnboundMethod' => [['unbound_method', nil]],
  'Module' => [%w[module String]],
  'Class' => [%w[module String]],
  'Object' => [['object', nil]],
  'Kernel' => [['object', nil]],
  'BasicObject' => [['basic_object', nil]],
  'Comparable' => [['int', 1], %w[string a]],
  'Enumerable' => [['array', [1, 2]]],
  'Enumerator' => [['enumerator', nil]],
  'Enumerator::Lazy' => [['lazy', nil]],
  'Exception' => [%w[exception x]],
  'StandardError' => [%w[exception x]],
  'RuntimeError' => [%w[exception x]],
  'ArgumentError' => [%w[exception x]],
  'KeyError' => [%w[exception x]],
  'NameError' => [%w[exception x]],
  'NoMethodError' => [%w[exception x]],
  'FrozenError' => [%w[exception x]],
  'LocalJumpError' => [%w[exception x]],
  'StopIteration' => [%w[exception x]],
  'LoadError' => [%w[exception x]],
  'SyntaxError' => [%w[exception x]],
  'SystemExit' => [%w[exception x]],
  'SignalException' => [%w[exception x]],
  'Interrupt' => [%w[exception x]],
  'UncaughtThrowError' => [%w[exception x]],
  'Gem::Version' => [['gem_version', '1.0']],
  'Gem::Requirement' => [['gem_requirement', '>= 1.0']],
  'StringIO' => [%w[stringio abc]],
  'File' => [['file', nil]],
  'File::Stat' => [['file_stat', nil]],
  'IO' => [['io', nil]],
  'Dir' => [['dir', nil]],
  'Binding' => [['binding', nil]],
  'Struct' => [['struct', nil]],
  'Data' => [['data', nil]],
  'Random' => [['random', nil]],
  'Encoding::Converter' => [['encoding_converter', nil]],
  'Thread::Mutex' => [['mutex', nil]],
  'Thread::Queue' => [['queue', nil]],
  'Thread::SizedQueue' => [['sized_queue', [1]]],
  'TracePoint' => [['tracepoint', nil]],
  'RubyVM::InstructionSequence' => [['iseq', nil]],
  'RubyVM::AbstractSyntaxTree::Node' => [['ast_node', nil]],
  'RubyVM::AbstractSyntaxTree::Location' => [['ast_location', nil]],
  'ObjectSpace::WeakMap' => [['weak_map', nil]],
  'ObjectSpace::WeakKeyMap' => [['weak_key_map', nil]]
}.freeze

# RBS core aliases whose concrete values are cheap to build in the child.
ALIAS_VALUES = {
  'string' => [%w[string a]],
  'int' => [['int', 1]],
  'real' => [['int', 1], ['float', 1.5]],
  'boolish' => [['true', nil], ['false', nil]],
  'interned' => [%w[symbol a], %w[string a]],
  'path' => [['string', PROBE_FILE]],
  'double' => [['float', 1.0]],
  'encoding' => [%w[encoding UTF-8]],
  'selector' => [%w[symbol a]],
  'capture' => [['hash', {}]],
  '_ToS' => [%w[string a]],
  '_ToInt' => [['int', 1]],
  '_ToStr' => [%w[string a]],
  '_ToIO' => [['io', nil]],
  'io' => [['io', nil]],
  'io_timeout' => [['nil', nil]],
  'string?' => [%w[string a], ['nil', nil]],
  'boolish?' => [['true', nil]],
  'range' => [['range', [1, 3]]],
  'hash' => [['hash', { 'a' => 1 }]],
  'utc_to_local_zone' => [%w[string UTC]],
  'category' => [%w[string a]],
  'Warning::category' => [%w[symbol a]],
  'Warning::category?' => [%w[symbol a]]
}.freeze

PRIMITIVE_MATCHERS = {
  'Integer' => ->(value) { value.is_a?(Integer) },
  'Int' => ->(value) { value.is_a?(Integer) },
  'Float' => ->(value) { value.is_a?(Float) },
  'String' => ->(value) { value.is_a?(String) },
  'Symbol' => ->(value) { value.is_a?(Symbol) },
  'Numeric' => ->(value) { value.is_a?(Numeric) },
  'Array' => ->(value) { value.is_a?(Array) },
  'Hash' => ->(value) { value.is_a?(Hash) },
  'Set' => ->(value) { value.is_a?(Set) },
  'Range' => ->(value) { value.is_a?(Range) },
  'Regexp' => ->(value) { value.is_a?(Regexp) },
  'Time' => ->(value) { value.is_a?(Time) },
  'Encoding' => ->(value) { value.is_a?(Encoding) },
  'Module' => ->(value) { value.is_a?(Module) },
  'Class' => ->(value) { value.is_a?(Class) },
  'Proc' => ->(value) { value.is_a?(Proc) },
  'MatchData' => ->(value) { value.is_a?(MatchData) },
  'Pathname' => ->(value) { value.is_a?(Pathname) },
  'Complex' => ->(value) { value.is_a?(Complex) },
  'Rational' => ->(value) { value.is_a?(Rational) }
}.freeze

NAMED_TYPES = %w[untyped top bot nil self true false bool boolish].freeze

def ensure_gem(gem, fetch)
  dir = File.join(GEM_CACHE, "#{gem[:name]}-#{gem[:version]}")
  archive = File.join(GEM_CACHE, "#{gem[:name]}-#{gem[:version]}.gem")
  if File.directory?(dir)
    if File.file?(archive)
      actual = Digest::SHA256.file(archive).hexdigest
      raise "#{archive} has sha256 #{actual}, expected #{gem[:sha256]}" unless actual == gem[:sha256]
    end
    return dir
  end
  raise "no unpacked #{gem[:name]}-#{gem[:version]} at #{dir}; pass --fetch to download the pinned gem" unless fetch

  FileUtils.mkdir_p(GEM_CACHE)
  unless File.file?(archive)
    url = "https://rubygems.org/gems/#{gem[:name]}-#{gem[:version]}.gem"
    download(url, archive)
  end
  actual = Digest::SHA256.file(archive).hexdigest
  raise "#{archive} has sha256 #{actual}, expected #{gem[:sha256]}" unless actual == gem[:sha256]

  Gem::Package.new(archive).extract_files(dir)
  dir
end

def download(url, destination, redirects = 3)
  raise "too many redirects fetching #{url}" if redirects.negative?

  response = Net::HTTP.get_response(URI(url))
  case response
  when Net::HTTPSuccess
    File.binwrite(destination, response.body)
  when Net::HTTPRedirection
    download(response['location'], destination, redirects - 1)
  else
    raise "GET #{url} returned #{response.code}"
  end
end

# Converts the pinned core files one by one through `tartan declarations`.
def convert_core(core_dir)
  methods = []
  diagnostics = 0
  Dir.glob(File.join(core_dir, '**', '*.rbs')).each do |source|
    Dir.mktmpdir('core-drift') do |tmp|
      output = File.join(tmp, 'declarations.json')
      _stdout, stderr, status = Open3.capture3(TARTAN_BIN, 'declarations', '-o', output, source)
      raise "tartan declarations failed on #{source}: #{stderr.strip}" if status.exitstatus == 2 || !File.file?(output)

      diagnostics += stderr.lines.map(&:strip).reject(&:empty?).size if status.exitstatus == 1
      document = JSON.parse(File.read(output))
      unless document['schema_version'] == 1 && document['methods'].is_a?(Array)
        raise "#{source}: document is not schema_version 1"
      end

      methods.concat(document['methods'])
    end
  end
  [methods, diagnostics]
end

def load_overrides
  return [] unless File.file?(OVERRIDES)

  document = JSON.parse(File.read(OVERRIDES))
  raise "#{OVERRIDES}: schema_version must be 1" unless document['schema_version'] == 1

  Array(document['overrides'])
end

def child_main(job_path, result_path)
  jobs = JSON.parse(File.read(job_path))
  original_env = ENV.to_h
  results = jobs.map do |job|
    Dir.children('.').each { |entry| FileUtils.rm_rf(entry) }
    ENV.replace(original_env)
    File.write(PROBE_FILE, 'abc')
    created = []
    begin
      receiver = build_value(job['receiver'])
      created << receiver
      args = job['args'].map { |descriptor| build_value(descriptor) }
      created.concat(args)
      kwargs = job['kwargs'].transform_values { |descriptor| build_value(descriptor) }
      created.concat(kwargs.values)
      old_stdout = $stdout
      old_stderr = $stderr
      $stdout = StringIO.new
      $stderr = StringIO.new
      begin
        value = Timeout.timeout(2) do
          if kwargs.empty?
            receiver.public_send(job['method'],
                                 *args)
          else
            receiver.public_send(job['method'], *args, **kwargs)
          end
        end
        class_name = value.class.name || value.class.superclass&.name || 'Object'
        { 'id' => job['id'], 'status' => 'ok', 'class' => class_name, 'value' => render_value(value) }
      ensure
        $stdout = old_stdout
        $stderr = old_stderr
      end
    rescue Timeout::Error
      { 'id' => job['id'], 'status' => 'error', 'error' => 'Timeout::Error' }
    rescue Exception => error # rubocop:disable Lint/RescueException
      { 'id' => job['id'], 'status' => 'error', 'error' => error.class.name }
    ensure
      close_values(created)
    end
  end
  File.write(result_path, JSON.generate(results))
end

# Builds a descriptor's value inside the child process.
def build_value(descriptor)
  kind, payload = descriptor
  case kind
  when 'nil' then nil
  when 'true' then true
  when 'false' then false
  when 'int', 'float', 'string', 'array', 'hash' then payload
  when 'symbol' then payload.to_sym
  when 'array_of' then [build_value(payload)]
  when 'hash_of' then { build_value(payload[0]) => build_value(payload[1]) }
  when 'tuple_of' then payload.map { |item| build_value(item) }
  when 'set_of' then Set.new([build_value(payload)])
  when 'regexp' then Regexp.new(payload)
  when 'range' then payload[0]..payload[1]
  when 'time' then Time.at(payload).utc
  when 'complex' then Complex(payload[0], payload[1])
  when 'rational' then Rational(payload[0], payload[1])
  when 'pathname' then Pathname.new(payload)
  when 'encoding' then Encoding.find(payload)
  when 'set' then Set.new(payload)
  when 'matchdata' then payload[0].match(Regexp.new(payload[1]))
  when 'proc' then -> { 1 }
  when 'method' then payload[0].method(payload[1].to_sym)
  when 'unbound_method' then String.instance_method(:length)
  when 'module' then Object.const_get(payload)
  when 'object' then Object.new
  when 'basic_object' then BasicObject.new
  when 'enumerator' then [1, 2].each
  when 'lazy' then [1, 2].lazy
  when 'exception' then RuntimeError.new(payload)
  when 'stringio' then StringIO.new(payload.to_s)
  when 'file' then File.open(PROBE_FILE, 'r+')
  when 'io' then File.open(PROBE_FILE, 'r')
  when 'file_stat' then File.stat(PROBE_FILE)
  when 'dir' then Dir.new('.')
  when 'gem_version' then Gem::Version.new(payload)
  when 'gem_requirement' then Gem::Requirement.new(payload)
  when 'binding' then binding
  when 'struct' then Struct.new(:a).new(1)
  when 'data' then Data.define(:a).new(1)
  when 'random' then Random.new(0)
  when 'encoding_converter' then Encoding::Converter.new('UTF-8', 'UTF-16')
  when 'mutex' then Thread::Mutex.new
  when 'queue' then Thread::Queue.new
  when 'sized_queue' then Thread::SizedQueue.new(payload[0])
  when 'tracepoint' then TracePoint.new(:line) { nil }
  when 'iseq' then RubyVM::InstructionSequence.compile('1')
  when 'ast_node' then RubyVM::AbstractSyntaxTree.parse('1')
  when 'ast_location' then RubyVM::AbstractSyntaxTree.parse('1').location
  when 'weak_map' then ObjectSpace::WeakMap.new
  when 'weak_key_map' then ObjectSpace::WeakKeyMap.new
  else raise "unknown descriptor #{kind}"
  end
end

def render_value(value)
  case value
  when nil, true, false, Numeric, String, Symbol then value.inspect
  when Array then "Array(#{value.size})"
  when Hash then "Hash(#{value.size})"
  when Range then "Range(#{value.begin.inspect}..#{value.end.inspect})"
  when Regexp, Time
    value.is_a?(Time) ? value.utc.strftime('%Y-%m-%dT%H:%M:%SZ') : value.inspect
  else value.class.name || value.class.superclass&.name || 'Object'
  end
end

def close_values(values)
  values.each do |value|
    next unless value.respond_to?(:close) && value.respond_to?(:closed?)

    value.close unless value.closed?
  rescue StandardError
    next
  end
end

def measure(entries, overrides)
  jobs, metadata, excluded = build_jobs(entries)
  results = run_child(jobs, 300)
  counters = Hash.new(0)
  reasons = Hash.new(0)
  raise_errors = Hash.new(0)
  mismatches = []
  drift_cases = []
  checked = Set.new
  results.each_with_index do |result, index|
    meta = metadata[index]
    entry = meta[:entry]
    counters[:calls] += 1
    if result['status'] != 'ok'
      counters[:raises] += 1
      raise_errors[result['error']] += 1
      next
    end
    checked << signature_key(entry)
    next if matches_type?(result['class'], entry['return_type'], entry['owner'])

    kind, reason = classify(entry, result['class'], result['value'], overrides)
    counters[:mismatches] += 1
    if kind == 'drift'
      counters[:drift] += 1
      drift_cases << {
        'signature' => "#{entry['owner']}#{entry['class_method'] ? '.' : '#'}#{entry['method']}",
        'declared' => entry['return_type'],
        'observed' => result['class'],
        'value' => result['value'],
        'repro' => repro_command(meta)
      }
    elsif kind == 'documented'
      counters[:documented] += 1
    else
      counters[:limitations] += 1
      reasons[reason] += 1
    end
    mismatches << {
      'signature' => "#{entry['owner']}#{entry['class_method'] ? '.' : '#'}#{entry['method']}/#{entry['params'].size}",
      'declared' => entry['return_type'],
      'observed' => result['class'],
      'value' => result['value'],
      'classification' => kind,
      'reason' => reason
    }
  end
  counters[:signatures_checked] = checked.size
  counters[:raise_errors] = raise_errors
  [counters, reasons, mismatches, drift_cases, excluded]
end

def build_jobs(entries)
  jobs = []
  metadata = []
  excluded = Hash.new(0)
  entries.each do |entry|
    reason = excluded_reason(entry)
    if reason
      excluded[reason] += 1
      next
    end
    recv_descs = receiver_descriptors(entry).first(2)
    param_options = entry['params'].map do |param|
      descriptors_for_type(param['type']).first(2)
    end
    combos = if param_options.empty?
               [[]]
             else
               param_options[0].product(*param_options[1..]).first(4)
             end
    used = false
    recv_descs.each do |recv_desc|
      combos.each do |combo|
        args, kwargs = call_arguments(entry['params'], combo)
        next if args.nil?

        id = jobs.size
        jobs << { 'id' => id, 'receiver' => recv_desc, 'method' => entry['method'], 'args' => args, 'kwargs' => kwargs }
        metadata << { entry: entry, receiver: recv_desc, args: args, kwargs: kwargs, combo: combo }
        used = true
      end
    end
    excluded['unbuildable arguments'] += 1 unless used
  end
  [jobs, metadata, excluded]
end

# Representative argument values for a declared parameter type.
def descriptors_for_type(type, depth = 0)
  return [['int', 1]] if depth > 3

  split_top(type).flat_map do |atom|
    atom = atom.strip
    next [] if atom.empty?

    base = atom_base(atom)
    args = atom_args(atom)
    if base == 'Array' && args
      inner = descriptors_for_type(args, depth + 1).first
      inner ? [['array', []], ['array_of', inner]] : [['array', []]]
    elsif base == 'Hash' && args
      key_text, value_text = split_top(args)
      key_desc = descriptors_for_type(key_text, depth + 1).first
      value_desc = descriptors_for_type(value_text, depth + 1).first
      key_desc && value_desc ? [['hash', {}], ['hash_of', [key_desc, value_desc]]] : [['hash', {}]]
    elsif base == 'Tuple' && args
      elements = split_top(args).map { |element| descriptors_for_type(element, depth + 1).first }.compact
      [['tuple_of', elements]]
    elsif base == 'Set' && args
      inner = descriptors_for_type(args, depth + 1).first
      inner ? [['set', []], ['set_of', inner]] : [['set', []]]
    elsif ALIAS_VALUES.key?(atom)
      ALIAS_VALUES[atom]
    elsif ALIAS_VALUES.key?(base)
      ALIAS_VALUES[base]
    else
      case base
      when 'untyped', 'top', 'boolish'
        [['int', 0], %w[string a], ['nil', nil], ['true', nil]]
      when 'Object'
        [['int', 0], %w[string a], ['nil', nil]]
      when 'bot', 'self'
        []
      when 'nil'
        [['nil', nil]]
      when 'true'
        [['true', nil]]
      when 'false'
        [['false', nil]]
      when 'bool'
        [['true', nil], ['false', nil]]
      when 'Integer', 'Int'
        [['int', 0], ['int', 1], ['int', -1]]
      when 'Float'
        [['float', 0.0], ['float', 1.0], ['float', -1.0]]
      when 'String'
        [['string', ''], ['string', 'a'], ['string', 'abc']]
      when 'Symbol'
        [%w[symbol a], %w[symbol b]]
      when 'Numeric'
        [['int', 1], ['float', 1.5], ['rational', [1, 2]]]
      when 'Array'
        [['array', []], ['array', [1]]]
      when 'Hash'
        [['hash', {}], ['hash', { 'a' => 1 }]]
      when 'Regexp'
        [%w[regexp a]]
      when 'Range'
        [['range', [1, 3]]]
      when 'Time'
        [['time', 0]]
      when 'Complex'
        [['complex', [1, 0]]]
      when 'Rational'
        [['rational', [1, 2]]]
      when 'Pathname'
        [['pathname', PROBE_FILE]]
      when 'Encoding'
        [%w[encoding UTF-8]]
      when 'Module', 'Class'
        [%w[module String]]
      when 'Proc'
        [['proc', nil]]
      when 'MatchData'
        [['matchdata', %w[abc b]]]
      when 'Set'
        [['set', [1, 2]]]
      when 'Method'
        [['method', %w[a length]]]
      when 'UnboundMethod'
        [['unbound_method', nil]]
      when 'Enumerable'
        [['array', [1, 2]], ['hash', { 'a' => 1 }]]
      when 'Comparable'
        [['int', 1], %w[string a]]
      when 'Enumerator'
        [['enumerator', nil]]
      when 'Enumerator::Lazy'
        [['lazy', nil]]
      when 'Gem::Version'
        [['gem_version', '1.0']]
      when 'Gem::Requirement'
        [['gem_requirement', '>= 1.0']]
      when 'StringIO'
        [%w[stringio abc]]
      when 'File'
        [['file', nil]]
      when 'File::Stat'
        [['file_stat', nil]]
      when 'IO'
        [['io', nil]]
      when 'Dir'
        [['dir', nil]]
      when 'Binding'
        [['binding', nil]]
      when 'Exception'
        [%w[exception x]]
      else
        if base =~ /\A[A-Z]\z/ || base =~ /\A[a-z_]/
          [['int', 1]]
        else
          [['object', nil]]
        end
      end
    end
  end.uniq(&:inspect)
end

def atom_args(atom)
  return nil unless atom.end_with?(')') && atom.include?('(')

  atom[(atom.index('(') + 1)..-2]
end

def excluded_reason(entry)
  method_name = entry['method']
  return 'setter or initialize' if method_name == 'initialize' || method_name.end_with?('=')
  return 'unsafe method' if SKIP_METHODS.include?(method_name)

  owner = entry['owner']
  if entry['class_method']
    return 'module method that mutates global state' if SKIP_CLASS_METHODS.fetch(owner, []).include?(method_name)
    return 'owner constant not defined' if resolve_constant(owner, nil).nil?

    return nil
  end
  return 'no receiver family' unless RECEIVERS.key?(owner)
  return 'too many parameters' if entry['params'].size > 3

  nil
end

def resolve_constant(name, owner)
  candidates = [name]
  if owner
    parts = owner.split('::')
    parts.length.downto(1) { |count| candidates << "#{parts.first(count).join('::')}::#{name}" }
  end
  candidates.each do |candidate|
    return Object.const_get(candidate)
  rescue NameError
    next
  end
  nil
end

def receiver_descriptors(entry)
  if entry['class_method']
    [['module', entry['owner']]]
  else
    RECEIVERS[entry['owner']]
  end
end

def call_arguments(params, combo)
  args = []
  kwargs = {}
  params.each_with_index do |param, index|
    descriptor = combo[index]
    case param['kind']
    when 'required', 'optional', 'rest' then args << descriptor
    when 'keyword' then kwargs[param['name'].to_s] = descriptor
    when 'keyword_rest' then next
    else return nil
    end
  end
  [args, kwargs]
end

def run_child(jobs, timeout_seconds)
  Dir.mktmpdir('core-drift-child') do |tmp|
    job_path = File.join(tmp, 'jobs.json')
    result_path = File.join(tmp, 'results.json')
    File.write(job_path, JSON.generate(jobs))
    pid = Process.spawn(RbConfig.ruby, File.expand_path(__FILE__), '--child', job_path, result_path,
                        chdir: tmp, out: File::NULL, err: File::NULL)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout_seconds
    loop do
      waited = Process.waitpid(pid, Process::WNOHANG)
      break if waited

      if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        Process.kill('KILL', pid)
        Process.waitpid(pid)
        raise 'the observation child timed out'
      end
      sleep 0.05
    end
    raise 'the observation child produced no results' unless File.file?(result_path)

    JSON.parse(File.read(result_path))
  end
end

def signature_key(entry)
  "#{entry['owner']}#{entry['class_method'] ? '.' : '#'}#{entry['method']}/#{entry['params'].map do |p|
    p['type']
  end.join(',')}"
end

def matches_type?(class_name, type, owner)
  split_top(type).any? do |raw|
    atom = raw.strip
    next false if atom.empty?

    class_matches?(class_name, atom_base(atom), owner)
  end
end

def class_matches?(observed_name, base, owner)
  case base
  when 'untyped', 'top', 'boolish', 'Object' then true
  when 'bot' then false
  when 'self'
    klass = resolve_name(owner, nil)
    observed = observed_class(observed_name)
    klass.is_a?(Module) && !observed.nil? && observed <= klass
  when 'nil' then observed_name == 'NilClass'
  when 'true' then observed_name == 'TrueClass'
  when 'false' then observed_name == 'FalseClass'
  when 'bool' then %w[TrueClass FalseClass].include?(observed_name)
  when 'Array', 'Tuple'
    observed = observed_class(observed_name)
    !observed.nil? && observed <= Array
  when 'Hash'
    observed = observed_class(observed_name)
    !observed.nil? && observed <= Hash
  when 'Set'
    observed = observed_class(observed_name)
    !observed.nil? && observed <= Set
  else
    if base =~ /\A[A-Z]\z/ || base =~ /\A[a-z_]/
      false
    else
      klass = resolve_name(base, owner)
      observed = observed_class(observed_name)
      if klass && observed
        observed <= klass
      elsif klass
        observed_name == klass.name
      else
        false
      end
    end
  end
end

def observed_class(name)
  return nil if name.nil? || name.empty?

  Object.const_get(name)
rescue NameError
  nil
end

def self_test
  problems = []
  entries = [
    {
      'owner' => 'Integer', 'method' => '+', 'class_method' => false,
      'params' => [{ 'name' => 'arg0', 'type' => 'Integer', 'kind' => 'required' }],
      'return_type' => 'String'
    }
  ]
  kind, = classify(entries.first, 'Integer', '1', [])
  problems << 'substituted type not classified as drift' unless kind == 'drift'

  alias_entry = entries.first.merge('return_type' => 'path')
  kind, reason = classify(alias_entry, 'Integer', '1', [])
  problems << 'alias not classified as limitation' unless kind == 'limitation' && reason == 'alias'

  generic_entry = entries.first.merge('return_type' => 'E')
  kind, reason = classify(generic_entry, 'Integer', '1', [])
  problems << 'generic not classified as limitation' unless kind == 'limitation' && reason == 'generic'

  documented = [{ 'receiver' => 'Int', 'method' => '+', 'arity' => 1, 'return_type' => 'String' }]
  kind, = classify(entries.first, 'Integer', '1', documented)
  problems << 'documented override not classified' unless kind == 'documented'

  base = { 'signatures_checked' => 100, 'drift' => 0, 'drift_cases' => [] }
  problems << 'checked drop not caught' unless baseline_problems(base,
                                                                 { signatures_checked: 99, drift: 0,
                                                                   drift_cases: [] }).any?
  problems << 'drift rise not caught' unless baseline_problems(base,
                                                               { signatures_checked: 100, drift: 1,
                                                                 drift_cases: [] }).any?

  Dir.mktmpdir('core-drift-self-test') do |dir|
    path = File.join(dir, 'baseline.json')
    write_baseline(path, { 'signatures_checked' => 42, 'drift' => 0 })
    problems << 'baseline round trip' unless read_baseline(path)['signatures_checked'] == 42
  end

  unless problems.empty?
    warn "core_drift self-test failed: #{problems.join(', ')}"
    exit 1
  end
  puts 'core_drift self-test: substituted type, aliases, overrides, checked drop and drift rise caught'
end

def classify(entry, result_class, _result_value, overrides)
  key = override_key(entry)
  return ['documented', 'existing override'] if overrides.any? { |item| override_entry_key(item) == key }

  type = entry['return_type'].to_s
  atoms = split_top(type).map(&:strip)
  return %w[limitation alias] if atoms.any? { |atom| alias_atom?(atom_base(atom)) }
  return %w[limitation generic] if atoms.any? { |atom| generic_atom?(atom_base(atom)) }

  owner = entry['owner']
  atoms.each do |atom|
    base = atom_base(atom)
    next if base.start_with?('Array(', 'Hash(', 'Tuple(', 'Set(')
    next if NAMED_TYPES.include?(base) || PRIMITIVE_MATCHERS.key?(base)
    next if base =~ /\A[A-Z]\z/
    next if resolve_name(base, owner)

    return %w[limitation namespace]
  end

  return %w[limitation nilability] if result_class == 'NilClass' && !atoms.include?('nil')

  ['drift', 'declared type did not accept the observed value']
end

def repro_command(metadata)
  entry = metadata[:entry]
  receiver = ruby_literal(metadata[:receiver])
  args = metadata[:args].map { |descriptor| ruby_literal(descriptor) }
  kwargs = metadata[:kwargs].map { |name, descriptor| "#{name}: #{ruby_literal(descriptor)}" }
  call_args = (args + kwargs).join(', ')
  requires = '-rpathname -rset -rstringio -rrubygems'
  "ruby #{requires} -e 'p (#{receiver}).public_send(:#{entry['method']}#{", #{call_args}" unless call_args.empty?})'"
end

def ruby_literal(descriptor)
  kind, payload = descriptor
  case kind
  when 'nil' then 'nil'
  when 'true' then 'true'
  when 'false' then 'false'
  when 'int', 'float', 'string', 'symbol', 'array', 'hash' then payload.inspect
  when 'array_of' then "[#{ruby_literal(payload)}]"
  when 'hash_of' then "{ #{ruby_literal(payload[0])} => #{ruby_literal(payload[1])} }"
  when 'tuple_of' then "[#{payload.map { |item| ruby_literal(item) }.join(', ')}]"
  when 'set_of' then "Set.new([#{ruby_literal(payload)}])"
  when 'regexp' then "/#{payload}/"
  when 'range' then "#{payload[0].inspect}..#{payload[1].inspect}"
  when 'time' then "Time.at(#{payload}).utc"
  when 'complex' then "Complex(#{payload[0]}, #{payload[1]})"
  when 'rational' then "Rational(#{payload[0]}, #{payload[1]})"
  when 'pathname' then "Pathname.new(#{payload.inspect})"
  when 'encoding' then "Encoding.find(#{payload.inspect})"
  when 'set' then "Set.new(#{payload.inspect})"
  when 'matchdata' then "#{payload[0].inspect}.match(/#{payload[1]}/)"
  when 'proc' then '-> { 1 }'
  when 'method' then "#{payload[0].inspect}.method(:#{payload[1]})"
  when 'unbound_method' then 'String.instance_method(:length)'
  when 'module' then payload
  when 'object' then 'Object.new'
  when 'basic_object' then 'BasicObject.new'
  when 'enumerator' then '[1, 2].each'
  when 'lazy' then '[1, 2].lazy'
  when 'exception' then "RuntimeError.new(#{payload.inspect})"
  when 'stringio' then "StringIO.new(#{payload.to_s.inspect})"
  when 'file', 'io' then "File.open(#{PROBE_FILE.inspect}, 'r+')"
  when 'file_stat' then "File.stat(#{PROBE_FILE.inspect})"
  when 'dir' then "Dir.new('.')"
  when 'gem_version' then "Gem::Version.new(#{payload.inspect})"
  when 'gem_requirement' then "Gem::Requirement.new(#{payload.inspect})"
  when 'struct' then 'Struct.new(:a).new(1)'
  when 'data' then 'Data.define(:a).new(1)'
  when 'random' then 'Random.new(0)'
  when 'encoding_converter' then "Encoding::Converter.new('UTF-8', 'UTF-16')"
  when 'mutex' then 'Thread::Mutex.new'
  when 'queue' then 'Thread::Queue.new'
  when 'sized_queue' then "Thread::SizedQueue.new(#{payload[0]})"
  when 'tracepoint' then 'TracePoint.new(:line) { nil }'
  when 'iseq' then "RubyVM::InstructionSequence.compile('1')"
  when 'ast_node' then "RubyVM::AbstractSyntaxTree.parse('1')"
  when 'ast_location' then "RubyVM::AbstractSyntaxTree.parse('1').location"
  when 'weak_map' then 'ObjectSpace::WeakMap.new'
  when 'weak_key_map' then 'ObjectSpace::WeakKeyMap.new'
  end
end

# Splits a declaration type on top-level `|` without breaking containers.
def split_top(text)
  parts = []
  depth = 0
  current = +''
  text.to_s.each_char do |char|
    if ['(', '['].include?(char)
      depth += 1
      current << char
    elsif [')', ']'].include?(char)
      depth -= 1
      current << char
    elsif char == '|' && depth.zero?
      parts << current.strip
      current = +''
    else
      current << char
    end
  end
  parts << current.strip
  parts
end

def atom_base(atom)
  atom.sub(/\(.*\z/m, '')
end

def override_key(entry)
  [normalize_receiver(entry['owner']), entry['method'], entry['params'].size]
end

def override_entry_key(item)
  [normalize_receiver(item['receiver']), item['method'], item['arity']]
end

def normalize_receiver(name)
  name == 'Int' ? 'Integer' : name
end

def resolve_name(name, owner)
  candidates = [name]
  if owner
    parts = owner.split('::')
    parts.length.downto(1) { |count| candidates << "#{parts.first(count).join('::')}::#{name}" }
  end
  candidates.each do |candidate|
    return Object.const_get(candidate)
  rescue NameError
    next
  end
  nil
end

def alias_atom?(atom)
  return false if NAMED_TYPES.include?(atom)

  last = atom.split('::').last
  return false if last.nil? || last.empty?
  return false if PRIMITIVE_MATCHERS.key?(atom) || %w[Array Hash Set Tuple Array( Hash( Tuple( Set(].include?(atom)
  return false if atom.start_with?('Array(', 'Hash(', 'Tuple(', 'Set(')

  last.match?(/\A[a-z_]/)
end

def generic_atom?(atom)
  atom.match?(/\A[A-Z]\z/)
end

def baseline_problems(baseline, counters)
  problems = []
  if counters[:signatures_checked] < baseline['signatures_checked'].to_i
    problems << "checked signatures fell from #{baseline['signatures_checked']} to #{counters[:signatures_checked]}"
  end
  problems << "drift rose from #{baseline['drift']} to #{counters[:drift]}" if counters[:drift] > baseline['drift'].to_i
  known = Array(baseline['drift_cases']).map { |item| item['signature'] }
  Array(counters[:drift_cases]).each do |item|
    problems << "new drift in #{item['signature']}" unless known.include?(item['signature'])
  end
  problems
end

def write_baseline(path, document)
  File.write(path, "#{JSON.pretty_generate(document)}\n")
end

def read_baseline(path)
  JSON.parse(File.read(path))
end

if ARGV[0] == '--child'
  child_main(ARGV[1], ARGV[2])
  exit 0
end

options = { fetch: false, check: false, save: false, json: false }
ARGV.each do |arg|
  case arg
  when '--fetch' then options[:fetch] = true
  when '--check' then options[:check] = true
  when '--save', '--write-baseline' then options[:save] = true
  when '--json' then options[:json] = true
  when '--self-test'
    self_test
    exit 0
  when '-h', '--help'
    puts 'Usage: ruby scripts/check_core_drift.rb [--fetch] [--check | --save] [--json] [--self-test]'
    exit 0
  else
    warn "core_drift: unknown option #{arg}"
    exit 2
  end
end

begin
  unless File.file?(TARTAN_BIN) && File.executable?(TARTAN_BIN)
    raise "tartan binary not found at #{TARTAN_BIN}; build with ./scripts/with_prism.sh shards build"
  end

  core_dir = File.join(ensure_gem(RBS_GEM, options[:fetch]), 'core')
  entries, diagnostics = convert_core(core_dir)
  overrides = load_overrides
  counters, reasons, mismatches, drift_cases, excluded = measure(entries, overrides)
  counters[:signatures_converted] = entries.size
  counters[:diagnostics] = diagnostics
  counters[:drift_cases] = drift_cases
  counters[:limitations_by_reason] = reasons

  if options[:json]
    payload = {
      'schema_version' => 1, 'gem' => RBS_GEM[:name], 'version' => RBS_GEM[:version],
      'signatures_converted' => entries.size, 'diagnostics' => diagnostics,
      'signatures_checked' => counters[:signatures_checked],
      'calls' => counters[:calls], 'raises' => counters[:raises], 'mismatches' => counters[:mismatches],
      'documented' => counters[:documented], 'limitations' => counters[:limitations],
      'limitations_by_reason' => reasons, 'drift' => counters[:drift],
      'drift_cases' => drift_cases, 'excluded' => excluded, 'raise_errors' => counters[:raise_errors],
      'mismatches_detail' => mismatches
    }
    puts JSON.generate(payload)
  else
    puts "core_drift: gem=#{RBS_GEM[:name]} version=#{RBS_GEM[:version]} converted=#{entries.size} " \
         "diagnostics=#{diagnostics} checked=#{counters[:signatures_checked]} calls=#{counters[:calls]} " \
         "raises=#{counters[:raises]} " \
         "mismatches=#{counters[:mismatches]} documented=#{counters[:documented]} " \
         "limitations=#{counters[:limitations]} drift=#{counters[:drift]}"
    mismatches.group_by { |item| [item['declared'], item['classification'], item['reason']] }
              .sort_by { |key, list| [-list.size, key.join('|')] }
              .first(30).each do |(declared, kind, reason), list|
      example = list.first
      puts "core_drift: #{list.size} #{kind} (#{reason}) declared=#{declared} " \
           "e.g. #{example['signature']} -> #{example['observed']} #{example['value']}"
    end
  end

  if options[:save]
    document = {
      'schema_version' => 1, 'gem' => RBS_GEM[:name], 'version' => RBS_GEM[:version],
      'signatures_converted' => entries.size, 'diagnostics' => diagnostics,
      'signatures_checked' => counters[:signatures_checked],
      'calls' => counters[:calls], 'raises' => counters[:raises], 'mismatches' => counters[:mismatches],
      'documented' => counters[:documented], 'limitations' => counters[:limitations],
      'limitations_by_reason' => reasons, 'drift' => counters[:drift], 'drift_cases' => drift_cases,
      'excluded' => excluded
    }
    write_baseline(BASELINE, document)
    puts "core_drift: wrote #{BASELINE.delete_prefix("#{ROOT}/")} for " \
         "#{counters[:signatures_checked]} checked signatures"
    exit 0
  end

  if options[:check]
    raise "baseline missing at #{BASELINE}" unless File.file?(BASELINE)

    baseline = read_baseline(BASELINE)
    problems = baseline_problems(baseline, counters)
    unless problems.empty?
      problems.each { |line| warn "core_drift: #{line}" }
      exit 1
    end
    puts 'core_drift: counters match the pinned baseline'
  end
rescue StandardError => error
  warn "core_drift: #{error.message}"
  exit 2
end
