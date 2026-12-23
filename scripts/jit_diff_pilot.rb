#!/usr/bin/env ruby
# frozen_string_literal: true

#
# Run the same thing under every engine of one Ruby version and compare what
# came out. Two modes:
#
#   program mode  one program, compared by the class and value it produced, the
#                 exception it raised, or the fact that the process died
#   suite mode    an external command such as a test suite, compared by exit
#                 status, the set of failing tests, and normalised output
#
# A difference is a lead, not a verdict. Two things keep a green run meaningful:
#
#   * Engines are grouped by version. Comparing 3.4 against 4.0 would mix JIT
#     behaviour with release differences and call the result a finding.
#   * Every program run reports compiled_iseq_count. Without it, "the engines
#     agree" may mean nothing more than "the JIT never compiled anything", and
#     the comparison would be YARV against YARV.
#
# Observations are normalised before comparison, because raw output carries
# object addresses, timings and seeds that differ between two runs of the same
# engine.
require 'digest'
require 'json'
require 'open3'
require 'optparse'
require 'tempfile'
require 'timeout'

ANSI = /\e\[[0-9;]*m/.freeze

# Remove what cannot be compared between two processes, keep what can.
define_method(:normalise_line, lambda do |line|
  line = line.gsub(ANSI, '').gsub(/0x[0-9a-f]+/, '0xADDR')
  line = line.gsub(/Finished in .*$/, 'Finished in TIME')
  line = line.gsub(%r{[\d.]+ (?:tests|assertions)/s}, 'RATE')
  line = line.gsub(/\bpid \d+/, 'pid PID')
  line = line.gsub(/\d{4}-\d\d-\d\dT[\d:.]+/, 'TIMESTAMP')
  line = line.gsub(/#\d+/, '#PID')
  line = line.gsub(/\d+\.\d+ (?:seconds?|s)\b/, 'TIME seconds')
  line = line.gsub(/\b(?:seed|SEED)[ =:]+\d+/, 'seed SEED')
  line = line.gsub(%r{/[\w.-]+(?:/[\w.-]+)*\.rb:\d+}, 'PATH.rb:LINE')
  # Temporary directories are per-run by construction.
  line = line.gsub(%r{(?:/private)?/var/folders/\S+|/tmp/\S+}, 'TMPPATH')
  line = line.gsub(/\bd\d{8}-\d+-\w+/, 'TMPDIR')
  line.rstrip
end)

define_method(:normalise_output, lambda do |text|
  text.lines.map { |line| normalise_line(line) }.join("\n")
end)

# Group engines by Ruby version, because engines from different versions are
# not comparable. A version without a binary is skipped, not failed.
module Engines
  define_singleton_method(:build, lambda do |options, mode|
    groups = []
    collect('3.4', options[:ruby34], %w[yjit], mode) { |group| groups << group }
    collect('4.0', options[:ruby40], %w[yjit zjit], mode) { |group| groups << group }
    groups
  end)

  define_singleton_method(:collect, lambda do |label, bin, flags, mode, &block|
    return if bin.nil? || !File.executable?(bin)

    engines = [engine("yarv-#{label}", bin, mode, nil)]
    flags.each do |flag|
      unless supported?(bin, flag, mode)
        # A silently missing engine would turn the whole comparison into an
        # interpreter compared against itself, which looks exactly like a pass.
        warn "engine #{flag} is not available on #{bin}; skipping it"
        next
      end

      engines << engine("#{flag}-#{label}", bin, mode, flag)
    end
    block.call({ version: label, engines: engines })
  end)

  define_singleton_method(:engine, lambda do |name, bin, mode, flag|
    return { name: name, bin: bin, env: flag ? { "RUBY_#{flag.upcase}_ENABLE" => '1' } : {} } if mode == :suite

    flags = ['--disable-gems']
    if flag
      flags << "--#{flag}"
      threshold = "--#{flag}-call-threshold=2"
      flags << threshold if supported?(bin, threshold, mode)
    end
    { name: name, bin: bin, flags: flags }
  end)

  define_singleton_method(:supported?, lambda do |bin, flag, mode|
    return flag_supported?(bin, flag) if mode == :suite

    _, _, status = Open3.capture3(bin, "--#{flag}", '-e', '0')
    status.success?
  rescue StandardError
    false
  end)

  define_singleton_method(:flag_supported?, lambda do |bin, flag|
    const = flag.upcase
    probe = "print((defined?(RubyVM::#{const}) && RubyVM::#{const}.respond_to?(:enabled?) && " \
            "RubyVM::#{const}.enabled?) ? 'yes' : 'no')"
    out, = Open3.capture3({ "RUBY_#{const}_ENABLE" => '1' }, bin, '-e', probe)
    out.strip == 'yes'
  rescue StandardError
    false
  end)
end

Observation = Struct.new(:engine, :exit_code, :signal, :timed_out, :ok,
                         :result_class, :result_inspect, :error_class,
                         :compiled, :invalidations, :stderr_tail, keyword_init: true) do
  # What the program observed, with the parts that cannot be compared removed.
  define_method(:fingerprint, lambda do
    [signal, timed_out, ok, result_class, result_inspect, error_class]
  end)

  define_method(:summary, lambda do
    return 'TIMEOUT' if timed_out
    return "CRASH(sig=#{signal}, exit=#{exit_code})" if signal || error_class == 'VM_CRASH_OR_NO_OUTPUT'

    evidence = "compiled=#{compiled} inv=#{invalidations}"
    if ok
      "OK #{result_class}(#{result_inspect}) [#{evidence}]"
    else
      "RAISE #{error_class}: #{result_inspect} [#{evidence}]"
    end
  end)
end

# The program runs inside a lambda so the wrapper can observe its value. A
# block permits class definitions and constant assignment, which a method body
# would reject.
WRAPPER = <<~RUBY
  require "json"
  stats = lambda do
    if defined?(RubyVM::ZJIT) && RubyVM::ZJIT.respond_to?(:enabled?) && RubyVM::ZJIT.enabled?
      s = RubyVM::ZJIT.stats
      { compiled: s[:compiled_iseq_count], inv: s[:invalidation_time_ns] }
    elsif defined?(RubyVM::YJIT) && RubyVM::YJIT.respond_to?(:enabled?) && RubyVM::YJIT.enabled?
      s = RubyVM::YJIT.runtime_stats
      { compiled: s[:compiled_iseq_count], inv: s[:invalidation_count] }
    else
      { compiled: 0, inv: 0 }
    end
  rescue StandardError
    { compiled: nil, inv: nil }
  end
  # An address is the one part of an inspect that cannot be compared.
  normalise = ->(value) { value.inspect.gsub(/0x[0-9a-f]+/, "0xADDR")[0, 160] }
  payload = lambda do
    __PAYLOAD__
  end
  begin
    res = payload.call
    observed = stats.call
    STDOUT.puts(JSON.generate(ok: true, result_class: res.class.name,
                              result_inspect: normalise.call(res),
                              compiled: observed[:compiled], inv: observed[:inv].to_s))
  rescue Exception => e
    observed = stats.call
    STDOUT.puts(JSON.generate(ok: false, error_class: e.class.name,
                              result_inspect: e.message.to_s[0, 160],
                              compiled: observed[:compiled], inv: observed[:inv].to_s))
  end
RUBY

# The harness checks itself. If these stop differing, the comparison is blind
# and a green run over the corpus would be meaningless.
CONTROLS = {
  'control:yjit_flag' => 'defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled? ? :yjit_on : :yjit_off',
  'control:zjit_flag' => 'defined?(RubyVM::ZJIT) && RubyVM::ZJIT.enabled? ? :zjit_on : :zjit_off'
}.freeze

# Runs one program snippet under every engine of one version and compares the
# observed result, exception and compilation counts.
class Pilot
  define_method(:initialize, lambda do |options|
    @options = options
    @groups = Engines.build(options, :program)
  end)

  define_method(:run, lambda do
    if @groups.empty?
      warn 'no Ruby binary given: pass --ruby34 PATH and/or --ruby40 PATH'
      return 2
    end
    lonely = @groups.select { |group| group[:engines].size < 2 }
    unless lonely.empty?
      # One engine is not a comparison, and it fails in the direction that looks
      # like success: every case agrees with itself.
      warn "nothing to compare for #{lonely.map { |g| g[:version] }.join(', ')}: only one engine is available"
      return 2
    end
    cases = collect_cases
    warn "engines: #{describe}"

    findings = []
    blind = []
    inactive = 0
    cases.each do |name, code|
      @groups.each do |group|
        observations = group[:engines].map { |engine| observe(engine, code) }
        # A control exists to disagree. Agreement there means the comparison is
        # blind, which is a worse result than a finding: it makes every other
        # case meaningless.
        if control?(name)
          # A control naming an engine that this version does not have cannot
          # disagree, so it is skipped rather than reported blind.
          next if group[:engines].none? { |engine| engine[:name].start_with?(control_engine(name)) }

          blind << { case: name, version: group[:version], observations: observations } unless diverged?(observations)
          next
        end
        inactive += 1 if observations.none? { |o| o.compiled.to_i.positive? }
        next unless diverged?(observations)

        findings << { case: name, version: group[:version], observations: observations }
        print_case(name, group[:version], observations, '[DIFF]') unless @options[:json]
      end
    end
    blind.each { |b| print_case(b[:case], b[:version], b[:observations], '[BLIND]') unless @options[:json] }

    report(cases.size, findings, inactive, blind)
    return 1 if @options[:fail_on_diff] && !(findings.empty? && blind.empty?)

    0
  end)

  private

  define_method(:describe, lambda do
    @groups.map { |g| "#{g[:version]}=#{g[:engines].map { |e| e[:name] }.join('/')}" }.join(' ')
  end)

  define_method(:control?, lambda do |name|
    name.start_with?('control:')
  end)

  define_method(:control_engine, lambda do |name|
    name.delete_prefix('control:').split('_').first
  end)

  define_method(:diverged?, lambda do |observations|
    baseline = observations.first
    observations.any? { |observation| observation.fingerprint != baseline.fingerprint }
  end)

  define_method(:report, lambda do |total, findings, inactive, blind|
    if @options[:json]
      puts JSON.pretty_generate(
        cases: total,
        engines: @groups.flat_map { |g| g[:engines].map { |e| e[:name] } },
        discrepancies: findings.map do |f|
          { case: f[:case], version: f[:version], results: f[:observations].map(&:to_h) }
        end,
        blind_controls: blind.map { |b| { case: b[:case], version: b[:version] } }
      )
      return
    end
    puts "\ncases=#{total} groups=#{@groups.size} discrepancies=#{findings.size} " \
         "blind_controls=#{blind.size} runs_without_compilation=#{inactive}"
  end)

  define_method(:collect_cases, lambda do
    cases = CONTROLS.dup
    dir = @options[:corpus_dir]
    return cases if dir.nil?

    unless Dir.exist?(dir)
      warn "corpus directory #{dir} does not exist"
      return cases
    end
    Dir.glob(File.join(dir, '**', '*.rb')).sort.each { |path| cases[File.basename(path)] = File.read(path) }
    cases
  end)

  define_method(:observe, lambda do |engine, code|
    Tempfile.create(['jit_diff_', '.rb']) do |file|
      file.write(WRAPPER.gsub('__PAYLOAD__') { code })
      file.flush
      captured = capture(engine, file.path)
      return captured if captured.is_a?(Observation)

      out, err, status = captured
      parsed = begin
        JSON.parse(out.lines.last.to_s)
      rescue StandardError
        nil
      end
      unless parsed
        return Observation.new(engine: engine[:name], exit_code: status&.exitstatus, signal: status&.termsig,
                               ok: false, error_class: 'VM_CRASH_OR_NO_OUTPUT', stderr_tail: err.lines.last(6).join)
      end
      Observation.new(engine: engine[:name], exit_code: status.exitstatus, signal: status.termsig,
                      ok: parsed['ok'], result_class: parsed['result_class'],
                      result_inspect: parsed['result_inspect'], error_class: parsed['error_class'],
                      compiled: parsed['compiled'], invalidations: parsed['inv'])
    end
  end)

  # Returns the process output, or a TIMEOUT observation when it had to be cut.
  define_method(:capture, lambda do |engine, path|
    Timeout.timeout(@options[:timeout]) do
      return Open3.capture3(engine[:bin], *engine[:flags], path)
    end
  rescue Timeout::Error
    Observation.new(engine: engine[:name], timed_out: true, ok: false, error_class: 'TIMEOUT')
  end)

  define_method(:print_case, lambda do |name, version, observations, tag|
    puts "\n#{tag} #{name} (#{version})"
    observations.each do |observation|
      puts "  #{observation.engine.ljust(10)} #{observation.summary}"
      tail = observation.stderr_tail
      puts "    stderr: #{tail.strip}" if tail && !tail.empty?
    end
  end)
end

SuiteRun = Struct.new(:engine, :exit_code, :timed_out, :failures, :counts,
                      :output_digest, :output, :duration, :leftovers, keyword_init: true) do
  define_method(:fingerprint, lambda do
    [timed_out, exit_code, failures.sort]
  end)

  define_method(:summary, lambda do
    return "TIMEOUT after #{duration}" if timed_out

    leftovers_text = leftovers ? ' left-processes=yes' : ''
    "exit=#{exit_code} #{counts} failures=#{failures.size} (#{duration})#{leftovers_text}"
  end)
end

# Runs an external command such as a test suite under every engine of one
# version and compares the pass/fail sets. A test that passes on YARV and fails
# on YJIT is the finding this exists for.
class SuitePilot
  define_method(:initialize, lambda do |options|
    @options = options
    @groups = Engines.build(options, :suite)
    @outputs = {}
    @stdout_path = File.join(Dir.tmpdir, "jit_diff_stdout.#{Process.pid}")
    @stderr_path = File.join(Dir.tmpdir, "jit_diff_stderr.#{Process.pid}")
  end)

  define_method(:run, lambda do
    if @groups.empty?
      warn 'no Ruby binary given: pass --ruby34 PATH and/or --ruby40 PATH'
      return 2
    end
    warn "engines: #{@groups.map { |g| "#{g[:version]}=#{g[:engines].map { |e| e[:name] }.join('/')}" }.join(' ')}"
    warn "command: #{@options[:suite_cmd]}#{" (in #{@options[:suite_dir]})" if @options[:suite_dir]}"

    findings = []
    notes = []
    @groups.each do |group|
      runs = group[:engines].map { |engine| run_suite(engine) }
      problems, differences = compare(runs)
      notes.concat(differences)
      next if problems.empty? && differences.empty?

      findings << { version: group[:version], runs: runs, problems: problems } unless problems.empty?
      print_findings(group, runs, problems, differences) unless @options[:json]
    end

    report(findings, notes)
    return 1 if @options[:fail_on_diff] && !findings.empty?
    return 1 if @options[:strict_output] && !notes.empty?

    0
  end)

  private

  define_method(:report, lambda do |findings, notes|
    if @options[:json]
      puts JSON.pretty_generate(
        command: @options[:suite_cmd],
        notes: notes,
        discrepancies: findings.map do |f|
          {
            version: f[:version],
            problems: f[:problems],
            runs: f[:runs].map { |r| r.to_h.slice(:engine, :exit_code, :timed_out, :failures, :counts, :duration) }
          }
        end
      )
      return
    end
    puts "\nsuite=#{@options[:suite_cmd]} groups=#{@groups.size} discrepancies=#{findings.size} " \
         "output_notes=#{notes.size}"
  end)

  # Behavioural divergence (a different verdict, a different failing set) and
  # textual divergence (different log output) are separated on purpose: a suite
  # that passes everywhere but logs a different path is not a bug, and letting
  # that fail the gate would train everyone to ignore it.
  define_method(:compare, lambda do |runs|
    baseline = runs.first
    problems = []
    notes = []
    if runs.any? { |r| r.exit_code != baseline.exit_code }
      problems << "status: #{baseline.engine}=#{baseline.exit_code} " \
                  "#{runs[1..].map { |r| "#{r.engine}=#{r.exit_code}" }.join(' ')}"
    end

    added = runs[1..].flat_map { |run| (run.failures - baseline.failures).map { |f| "#{f} (#{run.engine})" } }
    gone = runs[1..].flat_map { |run| (baseline.failures - run.failures).map { |f| "#{f} (#{run.engine})" } }
    problems << "fails only on #{added.join(', ')}" unless added.empty?
    problems << "passes only on #{gone.join(', ')}" unless gone.empty?
    if runs.any? { |r| r.counts != baseline.counts }
      problems << "counts differ: #{runs.map do |r|
        "#{r.engine}=#{r.counts}"
      end.join(' ')}"
    end

    leftovers = runs.select(&:leftovers).map(&:engine)
    notes << "processes outlived the suite: #{leftovers.join(', ')}" unless leftovers.empty?

    runs[1..].each do |run|
      next if run.output_digest == baseline.output_digest

      notes << "output differs (#{run.engine}): #{first_difference(baseline.engine, run.engine)}"
    end
    [problems, notes]
  end)

  define_method(:first_difference, lambda do |left_engine, right_engine|
    left = @outputs[left_engine].to_s.lines
    right = @outputs[right_engine].to_s.lines
    index = left.each_index.find { |i| left[i] != right[i] }
    return 'one output is longer' if index.nil?

    "#{left_engine}: #{left[index].to_s.strip[0, 120].inspect} " \
      "#{right_engine}: #{right[index].to_s.strip[0, 120].inspect}"
  end)

  # Output goes to files, not pipes, and the child runs in its own process
  # group.  A suite that leaves a daemon behind keeps an inherited pipe open
  # forever, which hangs a pipe-based reader long after the suite exited; a
  # file has no such problem, and a timeout can kill the whole group instead of
  # orphaning it.
  define_method(:run_suite, lambda do |engine|
    env = engine[:env].merge('PATH' => "#{File.dirname(engine[:bin])}:#{ENV.fetch('PATH', nil)}")
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    opts = { pgroup: true, out: @stdout_path, err: @stderr_path }
    opts[:chdir] = @options[:suite_dir] if @options[:suite_dir]
    pid = Process.spawn(env, @options[:suite_cmd], **opts)
    status = wait_for(pid)
    return SuiteRun.new(engine: engine[:name], timed_out: true, failures: [], duration: 'timeout') unless status

    text = "#{read(@stdout_path)}\n#{read(@stderr_path)}"
    normalised = normalise_output(text)
    @outputs[engine[:name]] = normalised
    # A suite that leaves a daemon behind would otherwise let the next engine
    # talk to the previous engine's server, so the leftovers are killed once
    # their existence has been recorded.
    leftovers = reap(pid)
    # Failures are read from the raw text: normalising paths would erase the
    # "spec/foo_spec.rb:12" identity this comparison is about.
    SuiteRun.new(engine: engine[:name], exit_code: status.exitstatus, failures: failures_of(text),
                 counts: counts_of(normalised), output_digest: Digest::SHA256.hexdigest(normalised),
                 output: normalised, leftovers: leftovers,
                 duration: format('%.1fs', Process.clock_gettime(Process::CLOCK_MONOTONIC) - started))
  end)

  # Whether anything outlived the suite, killing it either way.
  define_method(:reap, lambda do |pid|
    Process.kill(0, -pid)
    Process.kill('KILL', -pid)
    true
  rescue Errno::ESRCH, Errno::EPERM
    false
  end)

  # The child's status, or nil when the deadline passed and its group was killed.
  define_method(:wait_for, lambda do |pid|
    Timeout.timeout(@options[:suite_timeout]) { Process.wait2(pid).last }
  rescue Timeout::Error
    Process.kill('KILL', -pid)
    Process.wait(pid)
    nil
  rescue Errno::ESRCH
    nil
  end)

  # A suite may print bytes that are not valid UTF-8, and normalising a line
  # with such bytes raises. Replacing them keeps the comparison running; two
  # engines emitting the same bytes still compare equal.
  define_method(:read, lambda do |path|
    File.read(path).scrub('?')
  rescue StandardError
    ''
  end)

  # Failing test identities, in the two shapes this repository and most Ruby
  # projects produce: rspec's "rspec ./spec/foo_spec.rb:12" and minitest's
  # numbered "Failure:" block naming Class#test.
  define_method(:failures_of, lambda do |text|
    found = []
    pending = false
    text.each_line do |line|
      if line.match?(/^\s*\d+\) (?:Failure|Error):/)
        pending = true
        next
      end
      if pending
        if (match = line.match(/^\s*(\S+#\S+)\s*[\[(]/) || (match = line.match(/^\s*(\S+#\S+)\s*$/)))
          found << match[1]
          pending = false
        elsif !line.strip.empty?
          pending = false
        end
        next
      end
      found << Regexp.last_match(1) if (pattern = @options[:fail_pattern]) && line =~ pattern
      found << Regexp.last_match(1) if line.match(%r{^rspec (\./\S+:\d+)})
    end
    found.compact.uniq
  end)

  define_method(:counts_of, lambda do |text|
    text.lines.reverse_each do |line|
      return line.strip if line.match?(/^\d+ examples?, \d+ failures?/)
      return line.strip if line.match?(/^\d+ runs?, \d+ assertions?/)
      return line.strip if line.match?(/^\d+ tests?, \d+ assertions?, \d+ failures?/)
    end
    'no summary'
  end)

  define_method(:print_findings, lambda do |group, runs, problems, notes|
    puts "\n[#{problems.empty? ? 'NOTE' : 'DIFF'}] #{@options[:suite_cmd]} (#{group[:version]})"
    runs.each { |run| puts "  #{run.engine.ljust(10)} #{run.summary}" }
    problems.each { |problem| puts "  -> #{problem}" }
    notes.each { |note| puts "  .. #{note}" }
  end)
end

options = {
  ruby34: nil, ruby40: nil, corpus_dir: nil, suite_cmd: nil, suite_dir: nil, fail_pattern: nil,
  timeout: 5, suite_timeout: 900, json: false, fail_on_diff: false, strict_output: false
}
OptionParser.new do |opts|
  opts.banner = 'Usage: jit_diff_pilot.rb (--corpus-dir DIR | --suite-cmd CMD) [--ruby34 PATH] [--ruby40 PATH]'
  opts.on('--ruby34 PATH', 'Ruby 3.4 binary: YARV against YJIT') { |value| options[:ruby34] = value }
  opts.on('--ruby40 PATH', 'Ruby 4.0 binary: YARV against YJIT and ZJIT') { |value| options[:ruby40] = value }
  opts.on('--corpus-dir DIR', 'Directory of .rb programs to run') { |value| options[:corpus_dir] = value }
  opts.on('--suite-cmd CMD', 'Run CMD under every engine and compare pass/fail sets') do |value|
    options[:suite_cmd] = value
  end
  opts.on('--suite-dir DIR', 'Directory to run the suite in') { |value| options[:suite_dir] = value }
  opts.on('--fail-pattern REGEX', 'Extra regex naming a failing test') do |value|
    options[:fail_pattern] = Regexp.new(value)
  end
  opts.on('--timeout SECONDS', Integer, 'Per-program timeout (default 5)') { |value| options[:timeout] = value }
  opts.on('--suite-timeout SECONDS', Integer, 'Per-suite timeout (default 900)') do |value|
    options[:suite_timeout] = value
  end
  opts.on('--json', 'Print a JSON report') { options[:json] = true }
  opts.on('--fail-on-diff', 'Exit 1 when an engine disagrees') { options[:fail_on_diff] = true }
  opts.on('--strict-output', 'Exit 1 when only the output text differs') { options[:strict_output] = true }
end.parse!

exit((options[:suite_cmd] ? SuitePilot : Pilot).new(options).run)
