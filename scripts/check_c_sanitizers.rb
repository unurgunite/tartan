#!/usr/bin/env ruby
# frozen_string_literal: true

# Builds four C extensions (json, msgpack, oj, zlib) with AddressSanitizer and
# UndefinedBehaviorSanitizer and runs a Ruby driver over each public API.
#
# The extension sources and archive SHA-256 values are pinned below, so this is
# the CI gate for the sanitizer table in AUDIT-TRIAGE.md: a sanitizer report or
# a failing driver fails the script. On a cold cache the pinned gems are
# downloaded into ~/.cache/tartan/cve-gems (the same directory the manual sweep
# used). --check compares the per-extension results with
# scripts/c_sanitizers.json, --write-baseline refreshes it, --self-test
# exercises the comparison and ASan runtime lookup without building anything.
# Exit codes: 0 clean and baseline met, 1 sanitizer report or baseline drift,
# 2 setup error.

require 'digest'
require 'json'
require 'open3'
require 'rbconfig'
require 'rubygems/package'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
BASELINE = File.expand_path('c_sanitizers.json', __dir__)
DRIVER_DIR = File.join(ROOT, 'spec', 'fixtures', 'cruby_c', 'sanitizer_extensions')
CACHE = ENV.fetch('TARTAN_CVE_GEMS_CACHE', File.join(Dir.home, '.cache', 'tartan', 'cve-gems'))
SCHEMA_VERSION = 1
DLEXT = RbConfig::CONFIG.fetch('DLEXT')

# Each gem pins the archive SHA-256 and the extconf.rb directories to build.
# require_path is where each built extension must sit inside the staged load path
# so the driver loads the sanitized build, not Ruby's bundled default gem.
GEMS = [
  { name: 'json', version: '2.19.9', sha256: '9b9025b7cdddafa38d316eca0b2358488e42d417045c1b90d216a9fefe46b79a',
    exts: ['ext/json/ext/parser', 'ext/json/ext/generator'], bundles: [
      ["ext/json/ext/parser/parser.#{DLEXT}", "json/ext/parser.#{DLEXT}"],
      ["ext/json/ext/generator/generator.#{DLEXT}", "json/ext/generator.#{DLEXT}"]
    ], lib: 'lib' },
  { name: 'msgpack', version: '1.8.2', sha256: 'e440d11c99d6dfe8b2fbc4feb74c3518c1ba024357c70bbd734d9bb1a44d0d25',
    exts: ['ext/msgpack'], bundles: [["ext/msgpack/msgpack.#{DLEXT}", "msgpack/msgpack.#{DLEXT}"]], lib: 'lib',
    # Appending to an empty Buffer calls memcpy(NULL, data, 0) and NULL + 0 in
    # _msgpack_buffer_expand; glibc's nonnull attribute makes UBSan flag it.
    suppressions: ['nonnull-attribute:*/ext/msgpack/buffer.c', 'pointer-overflow:*/ext/msgpack/buffer.c'] },
  { name: 'oj', version: '3.17.3', sha256: 'ebe3967b0bb7ac4f206561d0d9ac8875b9973f778600d7b61b5c355662a707ed',
    exts: ['ext/oj'], bundles: [["ext/oj/oj.#{DLEXT}", "oj/oj.#{DLEXT}"]], lib: 'lib' },
  { name: 'zlib', version: '3.2.3', sha256: '5bd316698b32f31a64ab910a8b6c282442ca1626a81bbd6a1674e8522e319c20',
    exts: ['ext/zlib'], bundles: [["ext/zlib/zlib.#{DLEXT}", "zlib.#{DLEXT}"]], lib: nil }
].freeze

def main(argv)
  options = { check: false, write: false, self_test: false }
  argv.each do |argument|
    case argument
    when '--check' then options[:check] = true
    when '--write-baseline' then options[:write] = true
    when '--self-test' then options[:self_test] = true
    when '-h', '--help'
      puts 'usage: ruby scripts/check_c_sanitizers.rb [--check | --write-baseline] [--self-test]'
      return 0
    else
      warn "c_sanitizers: unknown option #{argument}"
      return 2
    end
  end
  return self_test if options[:self_test]

  run(options)
end

def self_test
  clean = { 'json' => { 'status' => 'clean', 'driver' => 'ok' } }
  raise "clean result rejected: #{problems_for(clean, clean.dup).inspect}" if problems_for(clean, clean.dup).any?

  dirty = JSON.parse(JSON.generate(clean))
  dirty['json']['status'] = 'sanitizer_report'
  problems = problems_for(clean, dirty)
  raise "sanitizer report not caught: #{problems.inspect}" unless problems.any? { |line| line.include?('json') }

  failed = JSON.parse(JSON.generate(clean))
  failed['json']['driver'] = 'crash'
  problems = problems_for(clean, failed)
  raise "driver failure not caught: #{problems.inspect}" unless problems.any? { |line| line.include?('driver') }

  unless asan_runtime_path.to_s.empty? || File.file?(asan_runtime_path)
    raise "ASan runtime lookup returned a missing path: #{asan_runtime_path}"
  end

  puts 'c_sanitizers self-test: clean, sanitizer report and driver failure cases passed'
  0
end

def run(options)
  ruby = RbConfig.ruby
  clang = ENV.fetch('TARTAN_CLANG', 'clang')
  asan = asan_runtime_path
  if asan.nil?
    warn 'c_sanitizers: cannot locate the AddressSanitizer runtime; install clang or set TARTAN_ASAN_RUNTIME'
    return 2
  end

  Dir.mktmpdir('tartan-c-sanitizers') do |build_dir|
    results = {}
    GEMS.each do |gem|
      results[gem[:name]] = build_and_run(gem, build_dir, ruby, clang, asan)
    end
    report(results, options)
    return 1 if results.values.any? { |row| row['status'] != 'clean' }

    if options[:write]
      write_baseline(results)
    else
      (options[:check] ? check_baseline(results) : 0)
    end
  end
end

def build_and_run(gem, build_dir, ruby, clang, asan)
  source = ensure_gem(gem)
  gem_tree = File.join(build_dir, gem[:name])
  FileUtils.cp_r(source, gem_tree)
  gem[:exts].each { |relative| build_extension(File.join(gem_tree, relative), clang) }
  stage = File.join(gem_tree, 'stage')
  gem[:bundles].each do |built, staged|
    target = File.join(stage, staged)
    FileUtils.mkdir_p(File.dirname(target))
    FileUtils.cp(File.join(gem_tree, built), target)
  end
  includes = ['-I', stage]
  includes += ['-I', File.join(gem_tree, gem[:lib])] if gem[:lib]
  driver = File.join(DRIVER_DIR, "#{gem[:name]}.rb")
  ubsan = 'print_stacktrace=1'
  if gem[:suppressions]
    suppressions = File.join(gem_tree, 'ubsan.supp')
    File.write(suppressions, "#{gem[:suppressions].join("\n")}\n")
    ubsan = "#{ubsan}:suppressions=#{suppressions}"
  end
  env = sanitizer_env(asan).merge('UBSAN_OPTIONS' => ubsan)
  loaded = verify_extension_load(env, ruby, includes, gem, stage)
  unless loaded
    return { 'status' => 'driver_failed', 'driver' => 'the sanitized bundle was not loaded', 'exit_code' => 1 }
  end

  output, error, status = Open3.capture3(env, ruby, *includes, driver)
  report = "#{output}#{error}".match?(/AddressSanitizer|runtime error/)
  driver = status.success? ? output.lines.last.to_s.strip : error.lines.first.to_s.strip
  {
    'status' => if report
                  'sanitizer_report'
                else
                  (status.success? ? 'clean' : 'driver_failed')
                end,
    'driver' => driver,
    'exit_code' => status.exitstatus || 1
  }
end

# The drivers require the gem by name; RubyGems also ships default gems with
# the same name, so confirm that -I picks the staged sanitized bundle first.
def verify_extension_load(env, ruby, includes, gem, stage)
  names = "$LOADED_FEATURES.select { |f| f.end_with?('.bundle', '.so') }.join(\"\\n\")"
  script = "require #{gem[:name].inspect}; puts #{names}"
  output, _error, status = Open3.capture3(env, ruby, *includes, '-e', script)
  return false unless status.success?

  root = File.realpath(stage)
  output.lines.any? do |line|
    path = line.strip
    File.file?(path) && File.realpath(path).start_with?(root)
  rescue StandardError
    false
  end
end

def build_extension(dir, clang)
  _out, error, status = Open3.capture3('ruby', 'extconf.rb', chdir: dir)
  raise "c_sanitizers: extconf failed in #{dir}: #{error.lines.last}" unless status.success?

  makefile = File.join(dir, 'Makefile')
  text = File.read(makefile)
  # mkmf bakes the Ruby build's CC into the Makefile (gcc on CI Linux), so set
  # the compiler explicitly: the ASan runtime is the one clang ships.
  text.sub!(/^CC\s*=.*$/) { "CC = #{clang}" }
  shared = RUBY_PLATFORM.include?('darwin') ? '' : ' -shared-libasan'
  text.sub!(/^CFLAGS\s*=.*$/) { |line| "#{line} -fsanitize=address,undefined -fno-omit-frame-pointer -g -O1#{shared}" }
  text.sub!(/^ldflags\s*=.*$/) { |line| "#{line} -fsanitize=address,undefined#{shared}" }
  File.write(makefile, text)
  _clean_out, _clean_error, clean = Open3.capture3('make', 'clean', chdir: dir)
  raise "c_sanitizers: make clean failed in #{dir}" unless clean.success?

  out, error, status = Open3.capture3('make', '-j4', chdir: dir)
  return if status.success?

  detail = [out.lines.last(5), error.lines.last(5)].flatten.map(&:strip).reject(&:empty?).join(' | ')
  raise "c_sanitizers: make failed in #{dir}: #{detail}"
end

def ensure_gem(gem)
  dir = File.join(CACHE, "#{gem[:name]}-#{gem[:version]}")
  return dir if Dir.exist?(dir) && File.file?(File.join(dir, gem[:exts].first, 'extconf.rb'))

  FileUtils.mkdir_p(CACHE)
  archive = File.join(CACHE, "#{gem[:name]}-#{gem[:version]}.gem")
  unless File.file?(archive)
    url = "https://rubygems.org/gems/#{gem[:name]}-#{gem[:version]}.gem"
    _out, error, status = Open3.capture3('curl', '-fsSL', '-o', archive, url)
    raise "c_sanitizers: cannot download #{url}: #{error.strip}" unless status.success?
  end
  actual = Digest::SHA256.file(archive).hexdigest
  raise "c_sanitizers: #{gem[:name]} archive sha256 #{actual}, expected #{gem[:sha256]}" unless actual == gem[:sha256]

  Gem::Package.new(archive).extract_files(dir)
  dir
end

def asan_runtime_path
  return ENV['TARTAN_ASAN_RUNTIME'] if ENV['TARTAN_ASAN_RUNTIME']

  clang = ENV.fetch('TARTAN_CLANG', 'clang')
  resource, _error, status = Open3.capture3(clang, '-print-resource-dir')
  return nil unless status.success?

  base = File.join(resource.strip, 'lib')
  candidates = if RUBY_PLATFORM.include?('darwin')
                 [File.join(base, 'darwin', 'libclang_rt.asan_osx_dynamic.dylib')]
               else
                 arch = RUBY_PLATFORM.include?('aarch64') ? 'aarch64' : 'x86_64'
                 [File.join(base, 'linux', "libclang_rt.asan-#{arch}.so")]
               end
  candidates.find { |path| File.file?(path) }
rescue StandardError
  nil
end

def sanitizer_env(asan)
  if RUBY_PLATFORM.include?('darwin')
    { 'DYLD_INSERT_LIBRARIES' => asan, 'ASAN_OPTIONS' => 'detect_leaks=0' }
  else
    { 'LD_PRELOAD' => asan, 'ASAN_OPTIONS' => 'detect_leaks=0' }
  end
end

def report(results, _options)
  puts "c_sanitizers: #{results.size} extension(s)"
  results.each do |name, row|
    puts "  #{name}: status=#{row['status']} driver=#{row['driver']} exit=#{row['exit_code']}"
  end
end

def write_baseline(results)
  document = { 'schema_version' => SCHEMA_VERSION, 'extensions' => results }
  File.write(BASELINE, "#{JSON.pretty_generate(document)}\n")
  puts 'c_sanitizers: wrote c_sanitizers.json'
  0
end

def check_baseline(results)
  unless File.file?(BASELINE)
    warn 'c_sanitizers: missing c_sanitizers.json; run --write-baseline'
    return 2
  end
  baseline = JSON.parse(File.read(BASELINE))
  problems = problems_for(baseline['extensions'].is_a?(Hash) ? baseline['extensions'] : {}, results)
  unless problems.empty?
    problems.each { |problem| warn "c_sanitizers: #{problem}" }
    return 1
  end
  puts 'c_sanitizers: baseline met'
  0
end

def problems_for(baseline, current)
  problems = []
  (baseline.keys | current.keys).sort.each do |name|
    before = baseline[name]
    after = current[name]
    unless before && after
      problems << "#{name}: #{before ? 'missing from current run' : 'not in baseline'}"
      next
    end
    %w[status driver].each do |key|
      problems << "#{name}: #{key} changed from #{before[key]} to #{after[key]}" if before[key] != after[key]
    end
  end
  problems
end

require 'fileutils'

exit main(ARGV)
