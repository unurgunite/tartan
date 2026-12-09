#!/usr/bin/env ruby
# frozen_string_literal: true
#
# Run the same program under every engine of one Ruby version and compare what
# the program observed: the class and value it produced, or the exception it
# raised, or that the process died. A difference is a lead, not a verdict - the
# point is to find where two engines disagree about one program.
#
# Two things keep a green run meaningful:
#
#   * Engines are grouped by version. Comparing 3.4 against 4.0 would mix JIT
#     behaviour with release differences and call the result a finding.
#   * Every run reports compiled_iseq_count. Without it, "the engines agree"
#     may mean nothing more than "the JIT never compiled anything", and the
#     comparison would be YARV against YARV.
#
# Observations are normalised before comparison, because a raw inspect carries
# object addresses and would differ between two runs of the same engine.
require "open3"
require "json"
require "optparse"
require "tempfile"
require "timeout"

Observation = Struct.new(:engine, :exit_code, :signal, :timed_out, :ok,
                         :result_class, :result_inspect, :error_class,
                         :compiled, :invalidations, :stderr_tail, keyword_init: true) do
  # What the program observed, with the parts that cannot be compared removed.
  def fingerprint
    [signal, timed_out, ok, result_class, result_inspect, error_class]
  end

  def summary
    return "TIMEOUT" if timed_out
    return "CRASH(sig=#{signal}, exit=#{exit_code})" if signal || error_class == "VM_CRASH_OR_NO_OUTPUT"

    evidence = "compiled=#{compiled} inv=#{invalidations}"
    if ok
      "OK #{result_class}(#{result_inspect}) [#{evidence}]"
    else
      "RAISE #{error_class}: #{result_inspect} [#{evidence}]"
    end
  end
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
    %<payload>s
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
  "control:yjit_flag" => "defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled? ? :yjit_on : :yjit_off",
  "control:zjit_flag" => "defined?(RubyVM::ZJIT) && RubyVM::ZJIT.enabled? ? :zjit_on : :zjit_off",
}.freeze

class Pilot
  def initialize(options)
    @options = options
    @groups = build_groups
  end

  def run
    if @groups.empty?
      warn "no Ruby binary given: pass --ruby34 PATH and/or --ruby40 PATH"
      return 2
    end
    cases = collect_cases
    warn "engines: #{@groups.map { |g| "#{g[:version]}=#{g[:engines].map { |e| e[:name] }.join("/")}" }.join(" ")}"

    findings = []
    inactive = 0
    cases.each do |name, code|
      @groups.each do |group|
        observations = group[:engines].map { |engine| observe(engine, code) }
        inactive += 1 if observations.none? { |o| o.compiled.to_i.positive? } && !control?(name)
        next unless diverged?(observations)

        findings << { case: name, version: group[:version], observations: observations }
        print_case(name, group[:version], observations, "[DIFF]") unless @options[:json]
      end
    end

    report(cases.size, findings, inactive)
    @options[:fail_on_diff] && !findings.empty? ? 1 : 0
  end

  private

  def control?(name)
    name.start_with?("control:")
  end

  def diverged?(observations)
    baseline = observations.first
    observations.any? { |observation| observation.fingerprint != baseline.fingerprint }
  end

  def report(total, findings, inactive)
    if @options[:json]
      puts JSON.pretty_generate(
        cases: total,
        engines: @groups.flat_map { |g| g[:engines].map { |e| e[:name] } },
        discrepancies: findings.map do |f|
          { case: f[:case], version: f[:version], results: f[:observations].map(&:to_h) }
        end
      )
      return
    end
    puts "\ncases=#{total} groups=#{@groups.size} discrepancies=#{findings.size} runs_without_compilation=#{inactive}"
  end

  def build_groups
    groups = []
    version("3.4", @options[:ruby34], %w[yjit]) { |engines, bin| groups << { version: "3.4", engines: engines } }
    version("4.0", @options[:ruby40], %w[yjit zjit]) { |engines, _| groups << { version: "4.0", engines: engines } }
    groups
  end

  def version(label, bin, flags)
    return if bin.nil? || !File.executable?(bin)

    engines = [{ name: "yarv-#{label}", bin: bin, flags: %w[--disable-gems] }]
    flags.each do |flag|
      next unless supported?(bin, "--#{flag}")

      engine_flags = ["--disable-gems", "--#{flag}"]
      threshold = "--#{flag}-call-threshold=2"
      engine_flags << threshold if supported?(bin, threshold)
      engines << { name: "#{flag}-#{label}", bin: bin, flags: engine_flags }
    end
    yield engines, bin
  end

  def supported?(bin, flag)
    _, _, status = Open3.capture3(bin, flag, "-e", "0")
    status.success?
  rescue StandardError
    false
  end

  def collect_cases
    cases = CONTROLS.dup
    dir = @options[:corpus_dir]
    return cases if dir.nil?

    unless Dir.exist?(dir)
      warn "corpus directory #{dir} does not exist"
      return cases
    end
    Dir.glob(File.join(dir, "**", "*.rb")).sort.each { |path| cases[File.basename(path)] = File.read(path) }
    cases
  end

  def observe(engine, code)
    Tempfile.create(["jit_diff_", ".rb"]) do |file|
      file.write(format(WRAPPER, payload: code))
      file.flush
      started = capture(engine, file.path)
      return started if started.is_a?(Observation)

      out, err, status = started
      parsed = (JSON.parse(out.lines.last.to_s) rescue nil)
      unless parsed
        return Observation.new(engine: engine[:name], exit_code: status&.exitstatus, signal: status&.termsig,
                               ok: false, error_class: "VM_CRASH_OR_NO_OUTPUT", stderr_tail: err.lines.last(6).join)
      end
      Observation.new(engine: engine[:name], exit_code: status.exitstatus, signal: status.termsig,
                      ok: parsed["ok"], result_class: parsed["result_class"],
                      result_inspect: parsed["result_inspect"], error_class: parsed["error_class"],
                      compiled: parsed["compiled"], invalidations: parsed["inv"])
    end
  end

  # Returns the process output, or a TIMEOUT observation when it had to be cut.
  def capture(engine, path)
    out = +""
    err = +""
    status = nil
    begin
      Timeout.timeout(@options[:timeout]) do
        out, err, status = Open3.capture3(engine[:bin], *engine[:flags], path)
      end
    rescue Timeout::Error
      return Observation.new(engine: engine[:name], timed_out: true, ok: false, error_class: "TIMEOUT")
    end
    [out, err, status]
  end

  def print_case(name, version, observations, tag)
    puts "\n#{tag} #{name} (#{version})"
    observations.each do |observation|
      puts "  #{observation.engine.ljust(10)} #{observation.summary}"
      tail = observation.stderr_tail
      puts "    stderr: #{tail.strip}" if tail && !tail.empty?
    end
  end
end

options = { ruby34: nil, ruby40: nil, corpus_dir: nil, timeout: 5, json: false, fail_on_diff: false }
OptionParser.new do |opts|
  opts.banner = "Usage: jit_diff_pilot.rb [--ruby34 PATH] [--ruby40 PATH] [--corpus-dir DIR]"
  opts.on("--ruby34 PATH", "Ruby 3.4 binary: YARV against YJIT") { |value| options[:ruby34] = value }
  opts.on("--ruby40 PATH", "Ruby 4.0 binary: YARV against YJIT and ZJIT") { |value| options[:ruby40] = value }
  opts.on("--corpus-dir DIR", "Directory of .rb programs to run") { |value| options[:corpus_dir] = value }
  opts.on("--timeout SECONDS", Integer, "Per-run timeout (default 5)") { |value| options[:timeout] = value }
  opts.on("--json", "Print a JSON report") { options[:json] = true }
  opts.on("--fail-on-diff", "Exit 1 when an engine disagrees") { options[:fail_on_diff] = true }
end.parse!
exit Pilot.new(options).run
