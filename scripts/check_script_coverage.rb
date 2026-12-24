#!/usr/bin/env ruby
# frozen_string_literal: true

# Measures line and branch coverage of the Ruby check scripts from their own
# self-tests with the built-in Coverage module in a subprocess, and ratchets
# the result against a JSON baseline.

require 'json'
require 'open3'
require 'rbconfig'
require 'stringio'
require 'tmpdir'

ROOT = File.expand_path(ENV['TARTAN_REPO_ROOT'] || File.expand_path('..', __dir__))
BASELINE_NAME = 'script_coverage.json'
SCHEMA_VERSION = 1

EXCLUDED = {
  'check_agrees.rb' => 'needs a built binary and Lean; exercised by check_agrees_spec',
  'check_self_coverage.rb' => 'needs a built binary; exercised by check_self_coverage_spec',
  'generate_contracts.rb' => 'one-off generator over a CRuby source tree',
  'install_clang_wheels.rb' => 'downloads the pinned wheels over the network',
  'jit_diff_pilot.rb' => 'needs several Ruby builds',
  'runtime_collector.rb' => 'loaded by RUBYOPT as a TracePoint collector; exercised by runtime_spec',
  'yjit_fixtures.rb' => 'needs a Ruby build with YJIT',
  'zjit_fixtures.rb' => 'needs a Ruby build with ZJIT'
}.freeze

PRELOAD = <<~RUBY
  require 'coverage'
  require 'json'
  Coverage.start(lines: true, branches: true)
  at_exit do
    out = ENV['TARTAN_SCRIPT_COVERAGE_OUT']
    target = ENV['TARTAN_SCRIPT_COVERAGE_TARGET']
    next if out.nil? || out.empty? || target.nil? || target.empty?

    cov = Coverage.result[target]
    next unless cov

    lines = cov[:lines] || []
    branches = cov[:branches] || {}
    line_covered = lines.count { |value| value && value.positive? }
    line_total = lines.count { |value| !value.nil? }
    branch_covered = 0
    branch_total = 0
    branches.each_value do |targets|
      targets.each_value do |count|
        branch_total += 1
        branch_covered += 1 if count.positive?
      end
    end
    payload = {
      target => {
        'lines' => [line_covered, line_total],
        'branches' => [branch_covered, branch_total]
      }
    }
    File.open(out, 'w') { |file| file.write(JSON.generate(payload)) }
  end
RUBY

def self_test
  Dir.mktmpdir('tartan-script-coverage-self') do |dir|
    Dir.mkdir(File.join(dir, 'scripts'))
    alpha = <<~RUBY
      def alpha(x)
        return 0 if x.nil?
        x > 1 ? 2 : 3
      end
      if ARGV.include?('--self-test')
        puts alpha(nil)
        puts alpha(2)
      end
    RUBY
    write_script(dir, 'alpha.rb', alpha)
    write_script(dir, 'beta.rb', "if ARGV.include?('--self-test')\n  puts 1\nend\n")
    options = { root: dir }
    saved_stdout = $stdout
    saved_stderr = $stderr
    $stdout = StringIO.new
    $stderr = StringIO.new
    begin
      raise 'first save should pass' unless check(dir, options.merge(save: true)).zero?
      raise 'clean check should pass' unless check(dir, options).zero?

      baseline = JSON.parse(File.read(File.join(dir, 'scripts', BASELINE_NAME)))
      alpha_row = baseline['scripts']['alpha.rb']
      raise "unexpected alpha lines #{alpha_row['lines']}" unless alpha_row['lines'][0] == alpha_row['lines'][1]
      unless alpha_row['branches'][0] < alpha_row['branches'][1]
        raise "alpha should leave one branch unexecuted: #{alpha_row['branches']}"
      end

      lowered = JSON.parse(JSON.generate(baseline))
      lowered['scripts']['alpha.rb']['lines'] = [alpha_row['lines'][1] + 1, alpha_row['lines'][1]]
      File.write(File.join(dir, 'scripts', BASELINE_NAME), JSON.pretty_generate(lowered))
      raise 'lowered line baseline should fail' if check(dir, options).zero?

      lowered = JSON.parse(JSON.generate(baseline))
      lowered['scripts']['alpha.rb']['branches'] = [alpha_row['branches'][1] + 1, alpha_row['branches'][1]]
      File.write(File.join(dir, 'scripts', BASELINE_NAME), JSON.pretty_generate(lowered))
      raise 'lowered branch baseline should fail' if check(dir, options).zero?

      File.write(File.join(dir, 'scripts', BASELINE_NAME), JSON.pretty_generate(baseline))
      write_script(dir, 'gamma.rb', "puts 1\n")
      raise 'new script without a self-test should fail' if check(dir, options).zero?

      File.delete(File.join(dir, 'scripts', 'gamma.rb'))

      write_script(dir, 'alpha.rb', alpha.sub("puts alpha(nil)\n  puts alpha(2)", 'puts alpha(2)'))
      raise 'removing a test branch should fail' if check(dir, options).zero?

      write_script(dir, 'alpha.rb', alpha)

      File.delete(File.join(dir, 'scripts', 'beta.rb'))
      raise 'deleting a measured script should fail' if check(dir, options).zero?
    ensure
      $stdout = saved_stdout
      $stderr = saved_stderr
    end
  end
  puts 'script_coverage self-test: line and branch ratchets, baseline rows and exclusions passed'
  0
end

def write_script(root, name, source)
  File.write(File.join(scripts_dir(root), name), source)
end

def check(root, options)
  strict_excluded = options[:root].nil? || File.expand_path(options[:root].to_s) == ROOT
  measured, problems = discover(root, strict_excluded)
  unless problems.empty?
    problems.each { |problem| warn "script_coverage: #{problem}" }
    return 1
  end

  preload_path = File.join(Dir.mktmpdir('tartan-script-coverage'), 'preload.rb')
  File.write(preload_path, PRELOAD)
  results = {}
  failures = []
  measured.each do |name|
    pair, error = run_self_test(root, name, preload_path)
    if error
      failures << error
    else
      results[name] = { 'lines' => pair[0], 'branches' => pair[1] }
    end
  end
  unless failures.empty?
    failures.each { |failure| warn "script_coverage: #{failure}" }
    return 1
  end

  if options[:save]
    rows = results.keys.sort.to_h do |name|
      [name, { 'lines' => results[name]['lines'], 'branches' => results[name]['branches'] }]
    end
    payload = { 'schema_version' => SCHEMA_VERSION, 'scripts' => rows }
    File.write(baseline_path(root), "#{JSON.pretty_generate(payload)}\n")
    puts "script_coverage: wrote #{BASELINE_NAME} for #{rows.size} scripts"
    puts "script_coverage: commit with `git add scripts/#{BASELINE_NAME} && " \
         "git commit -m \"[#{release_version(root)}] Refresh the script coverage baseline\"`"
    return 0
  end

  begin
    baseline = read_baseline(root)
  rescue JSON::ParseException => error
    warn "script_coverage: baseline is not valid JSON: #{error.message}"
    return 1
  rescue RuntimeError => error
    warn "script_coverage: #{error.message}"
    return 1
  end
  rows = baseline['scripts']
  problems = []
  results.keys.sort.each do |name|
    lines = results[name]['lines']
    branches = results[name]['branches']
    base = rows[name]
    if base.nil?
      problems << "#{name} has no baseline row (run --save to record it)"
      next
    end
    problems << "#{name} baseline is missing line coverage" if !base['lines'].is_a?(Array) || base['lines'].size != 2
    if !base['branches'].is_a?(Array) || base['branches'].size != 2
      problems << "#{name} baseline is missing branch coverage"
    end
    next if problems.any? { |problem| problem.start_with?("#{name} baseline") }

    line_problem = compare_pair("#{name} line", lines, base['lines'])
    branch_problem = compare_pair("#{name} branch", branches, base['branches'])
    problems << line_problem if line_problem
    problems << branch_problem if branch_problem
    puts format('script_coverage: %-24s lines %4d/%-4d (%5.1f%%) branches %4d/%-4d (%5.1f%%)',
                name, lines[0], lines[1], ratio(lines), branches[0], branches[1], ratio(branches))
  end
  rows.each_key do |name|
    next if results.key?(name) || EXCLUDED.key?(name)

    problems << "#{name} is in the baseline but is no longer a measured script"
  end
  unless problems.empty?
    problems.each { |problem| warn "script_coverage: #{problem}" }
    warn 'script_coverage: run `ruby scripts/check_script_coverage.rb --save` to refresh the baseline'
    return 1
  end
  puts "script_coverage: #{results.size} scripts at or above baseline"
  0
end

def discover(root, strict_excluded)
  names = script_names(root)
  measured = names.select { |name| self_test?(root, name) }
  problems = []
  names.each do |name|
    next if measured.include?(name) || EXCLUDED.key?(name)

    problems << "#{name} has no --self-test and is not listed in EXCLUDED with a reason"
  end
  EXCLUDED.each do |name, reason|
    problems << "#{name} is listed in EXCLUDED without a reason" if reason.strip.empty?
    if strict_excluded && !names.include?(name)
      problems << "#{name} is listed in EXCLUDED but scripts/#{name} does not exist"
    end
    problems << "#{name} is listed in EXCLUDED but also has a --self-test" if measured.include?(name)
  end
  [measured, problems]
end

def script_names(root)
  Dir.glob(File.join(scripts_dir(root), '*.rb')).map { |path| File.basename(path) }.sort
end

def self_test?(root, name)
  File.read(File.join(scripts_dir(root), name)).include?('--self-test')
end

def run_self_test(root, name, preload_path)
  out = File.join(Dir.mktmpdir('tartan-script-coverage'), 'coverage.json')
  target = File.expand_path(File.join(scripts_dir(root), name))
  env = {
    'RUBYOPT' => "-r#{preload_path}",
    'TARTAN_SCRIPT_COVERAGE_OUT' => out,
    'TARTAN_SCRIPT_COVERAGE_TARGET' => target,
    'TARTAN_REPO_ROOT' => root
  }
  script = File.join(scripts_dir(root), name)
  _stdout, stderr, status = Open3.capture3(env, RbConfig.ruby, script, '--self-test', chdir: root)
  return [nil, "#{name} --self-test failed: #{stderr.strip}"] unless status.success?
  return [nil, "#{name} self-test produced no coverage data"] unless File.file?(out)

  payload = JSON.parse(File.read(out))
  result = payload[target]
  return [nil, "#{name} self-test produced no coverage data"] unless result

  [[result['lines'], result['branches']], nil]
rescue JSON::ParseException => error
  [nil, "#{name} coverage data is not valid JSON: #{error.message}"]
end

def compare_pair(label, current, baseline)
  covered, total = current
  base_covered, base_total = baseline
  return nil if base_total.zero? || covered * base_total >= base_covered * total

  "#{label} coverage fell from #{base_covered}/#{base_total} " \
    "(#{format('%.1f', ratio(baseline))}%) to #{covered}/#{total} (#{format('%.1f', ratio(current))}%)"
end

def ratio(pair)
  covered, total = pair
  return 0.0 if total.zero?

  covered * 100.0 / total
end

def read_baseline(root)
  path = baseline_path(root)
  return { 'schema_version' => SCHEMA_VERSION, 'scripts' => {} } unless File.exist?(path)

  payload = JSON.parse(File.read(path))
  unless payload['schema_version'] == SCHEMA_VERSION && payload['scripts'].is_a?(Hash)
    raise "baseline #{path} is not schema_version #{SCHEMA_VERSION}"
  end

  payload
end

def baseline_path(root)
  File.join(scripts_dir(root), BASELINE_NAME)
end

def release_version(root)
  path = File.join(root, 'src', 'tartan', 'version.cr')
  version = File.file?(path) ? File.read(path)[/VERSION\s*=\s*"([^"]+)"/, 1] : nil
  version || '0.3.0'
end

def scripts_dir(root)
  File.join(root, 'scripts')
end

options = {}
self_test_mode = false
argv = ARGV.dup
until argv.empty?
  arg = argv.shift
  case arg
  when '--save' then options[:save] = true
  when '--self-test' then self_test_mode = true
  when '--root'
    options[:root] = argv.shift
    warn 'script_coverage: --root requires a directory' if options[:root].nil?
  else
    if arg.start_with?('--root=')
      options[:root] = arg.split('=', 2)[1]
    else
      warn "script_coverage: unknown option #{arg}"
      exit 2
    end
  end
end
root = options[:root] ? File.expand_path(options[:root]) : ROOT
exit_code = self_test_mode ? self_test : check(root, options)
exit exit_code
