require "json"
require "random/secure"

require "./contracts"
require "./frontends"
require "./ir"

module Tartan
  # Runs a Ruby command under a TracePoint collector and compares observed
  # argument and return classes with declared or statically inferred types.
  module Runtime
    extend self

    SCHEMA_VERSION = 1
    EXIT_OK        = 0
    EXIT_REFUTED   = 1
    EXIT_ERROR     = 2
    EXIT_COVERAGE  = 4

    class Error < Exception
    end

    struct SampleEntry
      include JSON::Serializable

      getter key : SampleNode
      getter value : SampleNode
    end

    struct SampleNode
      include JSON::Serializable

      @[JSON::Field(key: "class")]
      getter class_name : String = "Object"
      getter kind : String?
      getter size : Int32?
      getter elements : Array(SampleNode)?
      getter entries : Array(SampleEntry)?
    end

    struct ParamObservation
      include JSON::Serializable

      getter classes : Hash(String, Int32) = {} of String => Int32
      getter container : SampleNode?
    end

    struct ReturnObservation
      include JSON::Serializable

      getter classes : Hash(String, Int32) = {} of String => Int32
      getter containers : Array(SampleNode) = [] of SampleNode
    end

    struct Observation
      include JSON::Serializable

      getter file : String
      getter line : Int32
      getter calls : Int32
      getter params : Hash(String, ParamObservation) = {} of String => ParamObservation
      getter returns : ReturnObservation
    end

    struct CollectorViolation
      include JSON::Serializable

      getter kind : String
      getter symbol : String
      getter file : String
      getter line : Int32
      getter param : String?
      getter actual : String
      getter expected : String
    end

    struct ObservationFile
      include JSON::Serializable

      getter observations : Hash(String, Observation) = {} of String => Observation
      getter violations : Array(CollectorViolation) = [] of CollectorViolation
      getter c_calls : Hash(String, Int32) = {} of String => Int32
    end

    struct ObservedMethodEntry
      include JSON::Serializable

      getter symbol : String
      getter calls : Int32 = 0
    end

    struct ObservedReportFile
      include JSON::Serializable

      getter methods : Array(ObservedMethodEntry) = [] of ObservedMethodEntry
    end

    # Methods a `tartan runtime` report saw at least once, for `verify --runtime-report`.
    def observed_symbols(path : String) : Set(String)
      report = ObservedReportFile.from_json(File.read(path))
      symbols = Set(String).new
      report.methods.each { |method| symbols << method.symbol if method.calls.positive? }
      symbols
    end

    struct Baseline
      include JSON::Serializable

      getter schema_version : Int32 = SCHEMA_VERSION
      getter observed : Int32 = 0
      getter violated : Int32 = 0
      getter methods : Hash(String, String) = {} of String => String
    end

    # One observation request; the CLI and self-test fill it in.
    class Request
      getter command : Array(String)
      getter paths : Array(String)
      getter declarations_path : String?
      getter format : String
      getter? enforce : Bool
      getter? fail_fast : Bool
      getter baseline_path : String?
      getter write_baseline_path : String?
      getter samples : Int32
      getter depth : Int32
      getter? c_calls : Bool

      def initialize(
        @command : Array(String),
        @paths : Array(String),
        @declarations_path : String?,
        @format : String,
        @enforce : Bool,
        @fail_fast : Bool,
        @baseline_path : String?,
        @write_baseline_path : String?,
        @samples : Int32,
        @depth : Int32,
        @c_calls : Bool = false,
      )
      end
    end

    # What static analysis expects for one runtime method symbol.
    private class Expectation
      getter symbol : String
      getter file : String?
      getter line : Int32?
      getter params : Hash(String, IR::Type)
      getter return_type : IR::Type
      getter? cutoff : Bool
      getter? declared : Bool

      def initialize(
        @symbol : String,
        @file : String?,
        @line : Int32?,
        @params : Hash(String, IR::Type),
        @return_type : IR::Type,
        @cutoff : Bool = false,
        @declared : Bool = false,
      )
      end
    end

    # One comparison failure with the concrete observed class and expected type.
    struct Violation
      getter kind : String
      getter symbol : String
      getter file : String
      getter line : Int32
      getter param : String?
      getter actual : String
      getter expected : String
      getter reason : String

      def initialize(
        @kind : String,
        @symbol : String,
        @file : String,
        @line : Int32,
        @param : String?,
        @actual : String,
        @expected : String,
        @reason : String,
      )
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "kind", @kind
          json.field "symbol", @symbol
          json.field "file", @file
          json.field "line", @line
          json.field "param", @param
          json.field "actual", @actual
          json.field "expected", @expected
          json.field "reason", @reason
        end
      end
    end

    # One sampled container's status against an expected element type.
    struct ContainerResult
      getter role : String
      getter param : String?
      getter expected : String
      getter status : String
      getter? sampled : Bool
      getter detail : String?

      def initialize(@role, @param, @expected, @status, @sampled, @detail)
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "role", @role
          json.field "param", @param
          json.field "expected", @expected
          json.field "status", @status
          json.field "sampled", @sampled
          json.field "detail", @detail
        end
      end
    end

    struct ParamResult
      getter expected : String?
      getter observed : Array(String)
      getter status : String

      def initialize(@expected : String?, @observed : Array(String), @status : String)
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "expected", @expected
          json.field "observed", @observed
          json.field "status", @status
        end
      end
    end

    class MethodResult
      getter symbol : String
      getter file : String
      getter line : Int32
      getter calls : Int32
      getter status : String
      getter? cutoff : Bool
      getter return_type : String?
      getter observed_returns : Array(String)
      getter params : Hash(String, ParamResult)
      getter containers : Array(ContainerResult)
      getter violations : Array(Violation)

      def initialize(
        @symbol, @file, @line, @calls, @status, @cutoff,
        @return_type, @observed_returns, @params, @containers, @violations,
      )
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          write_header(json)
          json.field "params" { write_params(json) }
          json.field "containers" { write_containers(json) }
          json.field "violations" { write_violations(json) }
        end
      end

      private def write_header(json : JSON::Builder) : Nil
        json.field "symbol", @symbol
        json.field "file", @file
        json.field "line", @line
        json.field "calls", @calls
        json.field "status", @status
        json.field "cutoff", @cutoff
        json.field "return_type", @return_type
        json.field "observed_returns", @observed_returns
      end

      private def write_params(json : JSON::Builder) : Nil
        json.object do
          names = @params.keys
          names.sort!
          names.each { |name| json.field(name) { @params[name].to_json(json) } }
        end
      end

      private def write_containers(json : JSON::Builder) : Nil
        json.array { @containers.each(&.to_json(json)) }
      end

      private def write_violations(json : JSON::Builder) : Nil
        json.array { @violations.each(&.to_json(json)) }
      end
    end

    class Report
      getter methods : Array(MethodResult)
      getter summary : Hash(String, Int32)
      getter c_calls : Hash(String, Int32)

      def initialize(@methods, @c_calls : Hash(String, Int32) = {} of String => Int32)
        @summary = {
          "matches" => 0, "narrower" => 0, "violated" => 0,
          "unobserved" => 0, "observed_only" => 0,
          "observed" => 0, "sampled_containers" => 0,
          "unsampled_containers" => 0, "unsupported_containers" => 0,
          "narrower_containers" => 0, "violated_containers" => 0,
        }
        @methods.each do |method|
          @summary[method.status] = @summary.fetch(method.status, 0) + 1
          @summary["observed"] += 1 if method.calls.positive?
          method.containers.each do |container|
            @summary["sampled_containers"] += 1 if container.sampled?
            @summary["unsampled_containers"] += 1 if container.status == "unsampled"
            @summary["unsupported_containers"] += 1 if container.status == "unsupported"
            @summary["narrower_containers"] += 1 if container.status == "narrower"
            @summary["violated_containers"] += 1 if container.status == "violated"
          end
        end
      end

      def violations : Array(Violation)
        @methods.flat_map(&.violations)
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "schema_version", SCHEMA_VERSION
          json.field "methods" { json.array { @methods.each(&.to_json(json)) } }
          json.field "summary" { write_summary(json) }
          json.field "c_calls" { write_c_calls(json) } unless @c_calls.empty?
        end
      end

      private def write_c_calls(json : JSON::Builder) : Nil
        keys = @c_calls.keys
        keys.sort!
        json.object { keys.each { |key| json.field key, @c_calls[key] } }
      end

      private def write_summary(json : JSON::Builder) : Nil
        keys = @summary.keys
        keys.sort!
        json.object { keys.each { |key| json.field key, @summary[key] } }
      end

      def to_json : String
        JSON.build { |json| to_json(json) }
      end

      def to_text : String
        String.build do |io|
          @methods.each { |method| write_method(io, method) }
          write_c_calls_text(io)
          write_summary_text(io)
        end
      end

      private def write_c_calls_text(io : IO) : Nil
        return if @c_calls.empty?
        keys = @c_calls.keys
        keys.sort!
        keys.each { |key| io << "c_call " << key << " calls=" << @c_calls[key] << '\n' }
      end

      private def write_method(io : IO, method : MethodResult) : Nil
        io << method.file << ':' << method.line << ": " << method.symbol
        io << " [" << method.status << ", calls=" << method.calls << "]\n"
        write_return(io, method)
        method.params.each { |name, param| write_param(io, name, param) }
        method.containers.each { |container| write_container(io, container) }
        method.violations.each { |violation| write_violation(io, violation) }
      end

      private def write_return(io : IO, method : MethodResult) : Nil
        expected = method.return_type
        return unless expected
        io << "  return " << expected
        io << " observed=" << method.observed_returns.join(',') unless method.observed_returns.empty?
        io << '\n'
      end

      private def write_param(io : IO, name : String, param : ParamResult) : Nil
        io << "  param " << name << ' ' << param.expected
        io << " observed=" << param.observed.join(',') unless param.observed.empty?
        io << " (" << param.status << ")\n"
      end

      private def write_container(io : IO, container : ContainerResult) : Nil
        return if container.status == "observed_matches"
        io << "  container " << container.role
        io << ' ' << container.param if container.param
        io << ": " << container.status << " expected=" << container.expected
        io << " (" << container.detail << ')' if container.detail
        io << '\n'
      end

      private def write_violation(io : IO, violation : Violation) : Nil
        io << "  violation " << violation.kind
        io << ' ' << violation.param if violation.param
        io << ": " << violation.reason << '\n'
      end

      private def write_summary_text(io : IO) : Nil
        summary = @summary
        io << "summary: matches=" << summary["matches"] << " narrower=" << summary["narrower"]
        io << " violated=" << summary["violated"] << " unobserved=" << summary["unobserved"]
        io << " observed_only=" << summary["observed_only"]
        io << " sampled_containers=" << summary["sampled_containers"]
        io << " unsampled_containers=" << summary["unsampled_containers"]
        io << " unsupported_containers=" << summary["unsupported_containers"] << '\n'
      end
    end

    def observe(request : Request, output : IO, error : IO, input : IO) : Int32
      return EXIT_ERROR if request.command.empty?
      temp = File.join(Dir.tempdir, "tartan-runtime-#{Process.pid}-#{Random::Secure.hex(6)}.json")
      observe_run(request, temp, output, error, input)
    rescue ex : Contracts::Error | JSON::ParseException | File::Error
      error.puts "tartan runtime: #{ex.message}"
      EXIT_ERROR
    ensure
      File.delete(temp) if temp && File.exists?(temp)
    end

    private def observe_run(request : Request, temp : String, output : IO, error : IO, input : IO) : Int32
      expanded_paths = resolve_paths(request.paths, error) || return EXIT_ERROR
      declarations = load_declarations(request.declarations_path)
      collector = resolve_collector(error) || return EXIT_ERROR
      env = runtime_env(temp, expanded_paths, request, collector)
      status, child_output, child_error, data = run_observation(request.command, env, input, error, temp) || return EXIT_ERROR
      expectations = static_expectations(expanded_paths, declarations, error) || return EXIT_ERROR
      report = build_report(expectations, data, request.c_calls? ? data.c_calls : {} of String => Int32)
      code = report_exit_code(report, status.success?, request.baseline_path, request.write_baseline_path, error) || return EXIT_ERROR
      emit_child_output(child_output, child_error, request.format, output, error)
      emit_report(request.format, report, output)
      code
    end

    private def load_declarations(path : String?) : Contracts::Declarations::Set?
      return unless path
      Contracts::Declarations.load(path)
    end

    private def resolve_paths(paths : Array(String), error : IO) : Array(String)?
      expanded = paths.map { |path| File.expand_path(path) }
      expanded.each do |path|
        unless File.exists?(path)
          error.puts "tartan runtime: path not found: #{path}"
          return
        end
      end
      expanded.map! { |path| File.realpath(path) }
    end

    private def resolve_collector(error : IO) : String?
      collector = collector_path
      unless File.exists?(collector)
        error.puts "tartan runtime: collector not found at #{collector}"
        return
      end
      collector
    end

    private def run_observation(
      command : Array(String),
      env : Hash(String, String),
      input : IO,
      error : IO,
      temp : String,
    ) : Tuple(Process::Status, IO::Memory, IO::Memory, ObservationFile)?
      child_output = IO::Memory.new
      child_error = IO::Memory.new
      status = run_child(command, env, child_output, child_error, input, error) || return
      data = read_observations(temp, error) || return
      {status, child_output, child_error, data}
    end

    private def emit_report(format : String, report : Report, output : IO) : Nil
      if format == "json"
        output.puts report.to_json
      else
        output.print report.to_text
      end
    end

    # Runs a wrong declaration against a tiny Ruby program and expects a
    # violated report with exit code 1.  Used by `tartan runtime --self-test`.
    def self_test(error : IO) : Int32
      dir = File.join(Dir.tempdir, "tartan-runtime-selftest-#{Process.pid}-#{Random::Secure.hex(4)}")
      Dir.mkdir(dir)
      script, declarations = write_selftest_fixtures(dir)
      output = IO::Memory.new
      request = Request.new(["ruby", script], [dir], declarations, "json", false, false, nil, nil, 5, 2, false)
      code = observe(request, output, IO::Memory.new, IO::Memory.new)
      verify_selftest(code, output.to_s, error)
    rescue ex : Error | File::Error
      error.puts "tartan runtime: self-test failed: #{ex.message}"
      EXIT_ERROR
    ensure
      cleanup_selftest(dir)
    end

    private def write_selftest_fixtures(dir : String) : Tuple(String, String)
      sample = File.join(dir, "sample.rb")
      script = File.join(dir, "use.rb")
      declarations = File.join(dir, "declarations.json")
      File.write(sample, "class Sample\n  def echo(x)\n    x\n  end\nend\n")
      File.write(script, "require_relative 'sample'\nSample.new.echo('abc')\n")
      File.write(declarations, %({"schema_version":1,"source":"rbs","source_version":"tartan","methods":[{"owner":"Sample","method":"echo","class_method":false,"params":[{"name":"x","type":"Integer","kind":"required"}],"return_type":"Integer"}]}))
      {script, declarations}
    end

    private def verify_selftest(code : Int32, report : String, error : IO) : Int32
      unless code == EXIT_REFUTED && report.includes?(%("status":"violated")) && report.includes?("String is not Tartan.Ty.intTy")
        error.puts "tartan runtime: self-test failed (exit #{code}): #{report}"
        return EXIT_ERROR
      end
      EXIT_OK
    end

    private def cleanup_selftest(dir : String?) : Nil
      return unless dir && Dir.exists?(dir)
      Dir.glob(File.join(dir, "*")) { |file| File.delete(file) }
      Dir.delete(dir)
    end

    private def collector_path : String
      if explicit = ENV["TARTAN_RUNTIME_COLLECTOR"]?
        return File.expand_path(explicit)
      end
      candidates = ["scripts/runtime_collector.rb"]
      if executable = Process.executable_path
        dir = File.dirname(executable)
        candidates << File.join(dir, "scripts", "runtime_collector.rb")
        candidates << File.join(File.expand_path("..", dir), "scripts", "runtime_collector.rb")
      end
      found = candidates.find { |path| File.exists?(path) }
      File.expand_path(found || candidates.first)
    end

    private def runtime_env(temp : String, paths : Array(String), request : Request, collector : String) : Hash(String, String)
      declarations = request.declarations_path
      env = {
        "TARTAN_RUNTIME_OUT"          => temp,
        "TARTAN_RUNTIME_PATHS"        => paths.join(":"),
        "TARTAN_RUNTIME_ENFORCE"      => request.enforce? ? "1" : "0",
        "TARTAN_RUNTIME_FAIL_FAST"    => request.fail_fast? ? "1" : "0",
        "TARTAN_RUNTIME_SAMPLES"      => request.samples.to_s,
        "TARTAN_RUNTIME_DEPTH"        => request.depth.to_s,
        "TARTAN_RUNTIME_C_CALLS"      => request.c_calls? ? "1" : "0",
        "TARTAN_RUNTIME_DECLARATIONS" => declarations ? File.expand_path(declarations) : "",
      }
      current = ENV["RUBYOPT"]?
      env["RUBYOPT"] = current && !current.empty? ? "#{current} -r#{collector}" : "-r#{collector}"
      env
    end

    private def run_child(
      command : Array(String),
      env : Hash(String, String),
      child_output : IO::Memory,
      child_error : IO::Memory,
      input : IO,
      error : IO,
    ) : Process::Status?
      executable = command.first
      Process.run(executable, command[1..], env: env, input: input, output: child_output, error: child_error)
    rescue File::NotFoundError
      error.puts "tartan runtime: command not found: #{command.first}"
      nil
    rescue ex
      error.puts "tartan runtime: cannot run #{command.first}: #{ex.message}"
      nil
    end

    private def read_observations(path : String, error : IO) : ObservationFile?
      return ObservationFile.from_json("{}") unless File.exists?(path)
      ObservationFile.from_json(File.read(path))
    rescue ex : JSON::ParseException | File::Error
      error.puts "tartan runtime: cannot read collector output: #{ex.message}"
      nil
    end

    private def static_expectations(paths : Array(String), declarations : Contracts::Declarations::Set?, error : IO) : Hash(String, Expectation)?
      expectations = {} of String => Expectation
      cutoffs = ::Set(String).new
      source_files(paths).each do |file|
        collect_source_expectations(file, declarations, expectations, cutoffs)
      end
      add_declaration_expectations(expectations, declarations)
      apply_cutoffs(expectations, cutoffs)
      expectations
    rescue ex : Exception
      error.puts "tartan runtime: cannot translate source: #{ex.message}"
      nil
    end

    private def collect_source_expectations(
      file : String,
      declarations : Contracts::Declarations::Set?,
      expectations : Hash(String, Expectation),
      cutoffs : ::Set(String),
    ) : Nil
      result = Frontends.translate_file(file, declarations)
      result.methods.each { |method| expectations[method.symbol] = method_expectation(method, file) }
      result.cutoffs.each { |cutoff| cutoffs << cutoff.symbol }
    end

    private def add_declaration_expectations(
      expectations : Hash(String, Expectation),
      declarations : Contracts::Declarations::Set?,
    ) : Nil
      return unless declarations
      declarations.signatures.each do |signature|
        params = {} of String => IR::Type
        signature.params.each { |param| params[param.name] = param.type }
        existing = expectations[signature.symbol]?
        cutoff = existing ? existing.cutoff? : !signature.bindable?
        expectations[signature.symbol] = Expectation.new(
          signature.symbol, existing.try(&.file), existing.try(&.line),
          params, signature.return_type, cutoff, true,
        )
      end
    end

    private def apply_cutoffs(expectations : Hash(String, Expectation), cutoffs : ::Set(String)) : Nil
      cutoffs.each do |symbol|
        if expectation = expectations[symbol]?
          next if expectation.declared?
          expectations[symbol] = Expectation.new(
            expectation.symbol, expectation.file, expectation.line,
            expectation.params, expectation.return_type, true,
          )
        else
          expectations[symbol] = Expectation.new(symbol, nil, nil, {} of String => IR::Type, IR::Type::Top.new, true)
        end
      end
    end

    private def source_files(paths : Array(String)) : Array(String)
      files = [] of String
      paths.each do |path|
        if File.directory?(path)
          Dir.glob(File.join(path, "**", "*.{rb,cr}")).each { |file| files << file }
        elsif path.ends_with?(".rb") || path.ends_with?(".cr")
          files << path
        end
      end
      files.map! { |file| File.expand_path(file) }
      files.uniq!
      files.sort!
    end

    private def method_expectation(method : IR::Method, file : String) : Expectation
      params = {} of String => IR::Type
      method.params.each { |param| params[param.name] = param.type }
      line = method.span.try(&.start_line)
      Expectation.new(method.symbol, file, line, params, method.return_type, false)
    end

    private def build_report(
      expectations : Hash(String, Expectation),
      data : ObservationFile,
      c_calls : Hash(String, Int32) = {} of String => Int32,
    ) : Report
      symbols = expectations.keys + data.observations.keys + data.violations.map(&.symbol)
      symbols.uniq!
      symbols.sort!
      results = symbols.map do |symbol|
        build_method(symbol, expectations[symbol]?, data)
      end
      Report.new(results, c_calls)
    end

    private def observed_return_classes(observation : Observation?) : Array(String)
      return [] of String unless observation
      classes = observation.returns.classes.keys
      classes.sort!
      classes
    end

    private def build_method(symbol : String, expectation : Expectation?, data : ObservationFile) : MethodResult
      observation = data.observations[symbol]?
      expected_return = expectation ? expectation.return_type : nil
      observed = observed_return_classes(observation)
      params = build_params(observation, expectation)
      containers = build_containers(observation, expectation)
      calls = observation ? observation.calls : 0
      file = expectation.try(&.file) || observation.try(&.file) || ""
      line = observation ? observation.line : (expectation.try(&.line) || 0)
      violations = params_violations(symbol, observation, expectation) +
                   return_violations(symbol, observation, expectation) +
                   container_violations(symbol, containers, params, file, line)
      # A cutoff expectation is not a proof, so its observations are reported
      # without turning them into violations.
      violations.clear if expectation && expectation.cutoff? && !expectation.declared?
      status = method_status(symbol, observation, expectation, observed, params, violations)
      MethodResult.new(
        symbol, file, line, calls, status, expectation ? expectation.cutoff? : true,
        expected_return.try(&.to_lean), observed, params, containers, violations,
      )
    end

    private def build_params(observation : Observation?, expectation : Expectation?) : Hash(String, ParamResult)
      result = {} of String => ParamResult
      param_names(observation, expectation).each do |name|
        expected_type = expectation ? expectation.params[name]? : nil
        observed = observed_param_classes(observation, name)
        status = param_status(expected_type, observed)
        result[name] = ParamResult.new(expected_type.try(&.to_lean), observed, status)
      end
      result
    end

    private def param_names(observation : Observation?, expectation : Expectation?) : Array(String)
      names = [] of String
      names.concat(observation.params.keys) if observation
      names.concat(expectation.params.keys) if expectation
      names.uniq!
      names.sort!
      names
    end

    private def observed_param_classes(observation : Observation?, name : String) : Array(String)
      param = observation.try(&.params[name]?)
      return [] of String unless param
      classes = param.classes.keys
      classes.sort!
      classes
    end

    private def param_status(expected_type : IR::Type?, observed : Array(String)) : String
      return "observed_only" unless expected_type
      return "violated" if observed.any? { |klass| !class_matches?(klass, expected_type) }
      return "narrower" if narrower?(expected_type, observed)
      observed.empty? ? "unobserved" : "matches"
    end

    private def build_containers(observation : Observation?, expectation : Expectation?) : Array(ContainerResult)
      results = [] of ContainerResult
      return results unless observation && expectation
      append_return_containers(results, observation, expectation)
      append_param_containers(results, observation, expectation)
      results
    end

    private def append_return_containers(
      results : Array(ContainerResult),
      observation : Observation,
      expectation : Expectation,
    ) : Nil
      expected = expectation.return_type
      observation.returns.containers.each do |sample|
        status, detail = container_status(sample, expected)
        results << ContainerResult.new("return", nil, expected.to_lean, status, sampled?(sample), detail)
      end
    end

    private def append_param_containers(
      results : Array(ContainerResult),
      observation : Observation,
      expectation : Expectation,
    ) : Nil
      observation.params.each do |name, param|
        sample = param.container
        next unless sample
        expected = expectation.params[name]?
        next unless expected
        status, detail = container_status(sample, expected)
        results << ContainerResult.new("parameter", name, expected.to_lean, status, sampled?(sample), detail)
      end
    end

    private def sampled?(sample : SampleNode) : Bool
      items = sample.kind == "Array" ? sample.elements : sample.entries
      !items.nil? && !items.empty?
    end

    private def params_violations(
      symbol : String,
      observation : Observation?,
      expectation : Expectation?,
    ) : Array(Violation)
      violations = [] of Violation
      return violations unless observation && expectation
      observation.params.each do |name, observation_param|
        expected = expectation.params[name]?
        next unless expected
        classes = observation_param.classes.keys
        classes.sort!
        classes.each do |klass|
          next if class_matches?(klass, expected)
          violations << Violation.new(
            "parameter", symbol, observation.file, observation.line, name,
            klass, expected.to_lean, "#{klass} is not #{expected.to_lean}",
          )
        end
      end
      violations
    end

    private def return_violations(symbol : String, observation : Observation?, expectation : Expectation?) : Array(Violation)
      violations = [] of Violation
      return violations unless observation && expectation
      expected = expectation.return_type
      classes = observation.returns.classes.keys
      classes.sort!
      classes.each do |klass|
        next if class_matches?(klass, expected)
        violations << Violation.new(
          "return", symbol, observation.file, observation.line, nil,
          klass, expected.to_lean, "#{klass} is not #{expected.to_lean}",
        )
      end
      violations
    end

    private def container_violations(
      symbol : String,
      containers : Array(ContainerResult),
      params : Hash(String, ParamResult),
      file : String,
      line : Int32,
    ) : Array(Violation)
      violations = [] of Violation
      containers.each do |container|
        next unless container.status == "violated"
        param = container.param
        expected = param ? (params[param]?.try(&.expected) || container.expected) : container.expected
        actual = container.detail || "container element mismatch"
        violations << Violation.new(
          "container", symbol, file, line, param, actual, expected,
          "#{container.role}#{param ? " #{param}" : ""}: #{actual}",
        )
      end
      violations
    end

    private def method_status(
      symbol : String,
      observation : Observation?,
      expectation : Expectation?,
      observed_returns : Array(String),
      params : Hash(String, ParamResult),
      violations : Array(Violation),
    ) : String
      return "violated" unless violations.empty?
      unless observation
        return "unobserved"
      end
      unless expectation
        return "observed_only"
      end
      return "observed_only" if expectation.cutoff?
      narrower = narrower?(expectation.return_type, observed_returns) ||
                 params.values.any? { |param| param.status == "narrower" }
      narrower ? "narrower" : "matches"
    end

    private def report_exit_code(
      report : Report,
      child_success : Bool,
      baseline_path : String?,
      write_baseline_path : String?,
      error : IO,
    ) : Int32?
      if path = write_baseline_path
        write_baseline(path, report)
        error.puts "tartan runtime: wrote baseline #{path}"
      end
      if path = baseline_path
        gate = baseline_gate(report, path, error)
        return EXIT_ERROR if gate < 0
        return gate unless gate == 0
      end
      return EXIT_REFUTED unless report.violations.empty?
      child_success ? EXIT_OK : EXIT_ERROR
    end

    private def baseline_gate(report : Report, path : String, error : IO) : Int32
      baseline = load_baseline(path, error)
      return -1 unless baseline
      observed = report.summary["observed"]
      if observed < baseline.observed
        error.puts "tartan runtime: observed methods dropped from #{baseline.observed} to #{observed}"
        return EXIT_COVERAGE
      end
      if report.violations.size > baseline.violated
        error.puts "tartan runtime: violations rose from #{baseline.violated} to #{report.violations.size}"
        return EXIT_REFUTED
      end
      EXIT_OK
    end

    private def write_baseline(path : String, report : Report) : Nil
      content = JSON.build do |json|
        json.object do
          json.field "schema_version", SCHEMA_VERSION
          json.field "observed", report.summary["observed"]
          json.field "violated", report.summary["violated"]
          json.field "methods" do
            json.object do
              report.methods.each do |method|
                json.field method.symbol, method.status
              end
            end
          end
        end
      end
      File.write(path, content + "\n")
    end

    private def load_baseline(path : String, error : IO) : Baseline?
      unless File.exists?(path)
        error.puts "tartan runtime: baseline not found: #{path}"
        return
      end
      baseline = Baseline.from_json(File.read(path))
      if baseline.schema_version != SCHEMA_VERSION
        error.puts "tartan runtime: unsupported baseline schema #{baseline.schema_version}"
        return
      end
      baseline
    rescue ex : JSON::ParseException | File::Error
      error.puts "tartan runtime: cannot read baseline #{path}: #{ex.message}"
      nil
    end

    private def emit_child_output(
      child_output : IO::Memory,
      child_error : IO::Memory,
      format : String,
      output : IO,
      error : IO,
    ) : Nil
      if format == "json"
        error << child_output.to_s unless child_output.empty?
        error << child_error.to_s unless child_error.empty?
      else
        output << child_output.to_s unless child_output.empty?
        error << child_error.to_s unless child_error.empty?
      end
    end

    private def class_matches?(class_name : String, type : IR::Type) : Bool
      normalized = type.normalize
      case normalized
      when IR::Type::Top, IR::Type::SelfTy then true
      when IR::Type::Bot                   then false
      when IR::Type::Nominal               then nominal_matches?(class_name, normalized)
      when IR::Type::Union                 then normalized.members.any? { |member| class_matches?(class_name, member) }
      when IR::Type::Tuple                 then class_name == "Array"
      else                                      primitive_matches?(class_name, normalized)
      end
    end

    private def primitive_matches?(class_name : String, type : IR::Type) : Bool
      case type
      when IR::Type::NilTy    then class_name == "NilClass"
      when IR::Type::BoolTy   then class_name == "TrueClass" || class_name == "FalseClass"
      when IR::Type::IntTy    then class_name == "Integer"
      when IR::Type::FloatTy  then class_name == "Float"
      when IR::Type::StringTy then class_name == "String"
      when IR::Type::SymbolTy then class_name == "Symbol"
      else                         false
      end
    end

    private def nominal_matches?(class_name : String, type : IR::Type::Nominal) : Bool
      name = type.name
      return class_name == name if name == "Array" || name == "Hash" || name == "Range"
      return class_name == "TrueClass" || class_name == "FalseClass" if name == "Boolean"
      class_name == name || class_name.ends_with?("::#{name}")
    end

    private def narrower?(expected : IR::Type, observed : Array(String)) : Bool
      normalized = expected.normalize
      return false unless normalized.is_a?(IR::Type::Union)
      return false if observed.empty?
      return false unless observed.all? { |klass| class_matches?(klass, normalized) }
      covered = normalized.members.count do |member|
        observed.any? { |klass| class_matches?(klass, member) }
      end
      covered < normalized.members.size
    end

    private def container_status(sample : SampleNode, expected : IR::Type) : Tuple(String, String?)
      normalized = expected.normalize
      case normalized
      when IR::Type::Union   then container_union_status(sample, normalized)
      when IR::Type::Tuple   then container_tuple_status(sample, normalized)
      when IR::Type::Nominal then container_nominal_status(sample, normalized)
      when IR::Type::Top, IR::Type::SelfTy
        {"observed_matches", nil}
      else
        {"observed_matches", nil}
      end
    end

    private def container_union_status(sample : SampleNode, expected : IR::Type::Union) : Tuple(String, String?)
      statuses = expected.members.map { |member| container_status(sample, member) }
      exact = statuses.find { |result| result[0] == "observed_matches" }
      return exact if exact
      narrower = statuses.find { |result| result[0] == "narrower" }
      return narrower if narrower
      unsampled = statuses.find { |result| result[0] == "unsampled" }
      return unsampled if unsampled && statuses.none? { |result| result[0] == "violated" }
      {"violated", statuses.first[1]}
    end

    private def container_tuple_status(sample : SampleNode, expected : IR::Type::Tuple) : Tuple(String, String?)
      return {"violated", "expected tuple #{expected.to_lean} but observed #{sample.class_name}"} unless sample.kind == "Array"
      elements = sample.elements
      if elements.nil? || elements.empty?
        return {"unsampled", sample.size == 0 ? "empty collection" : "no elements sampled"}
      end
      return {"violated", "expected tuple of #{expected.elems.size} elements, observed #{sample.size}"} unless sample.size == expected.elems.size
      expected.elems.each_with_index do |elem, index|
        status, detail = container_status(elements[index], elem)
        return {"violated", "element #{index}: #{detail}"} if status == "violated"
      end
      {"observed_matches", nil}
    end

    private def container_nominal_status(sample : SampleNode, expected : IR::Type::Nominal) : Tuple(String, String?)
      case expected.name
      when "Array" then array_status(sample, expected)
      when "Hash"  then hash_status(sample, expected)
      when "Range" then {"observed_matches", nil}
      else              nominal_container_status(sample, expected)
      end
    end

    private def array_status(sample : SampleNode, expected : IR::Type::Nominal) : Tuple(String, String?)
      return {"violated", "expected Array but observed #{sample.class_name}"} unless sample.kind == "Array" || sample.class_name == "Array"
      return {"observed_matches", nil} if expected.args.empty?
      elements = sample.elements
      if elements.nil? || elements.empty?
        return {"unsampled", sample.size == 0 ? "empty collection" : "no elements sampled"}
      end
      check_elements(elements, expected.args[0])
    end

    private def hash_status(sample : SampleNode, expected : IR::Type::Nominal) : Tuple(String, String?)
      return {"violated", "expected Hash but observed #{sample.class_name}"} unless sample.kind == "Hash" || sample.class_name == "Hash"
      return {"observed_matches", nil} if expected.args.size < 2
      entries = sample.entries
      if entries.nil? || entries.empty?
        return {"unsampled", sample.size == 0 ? "empty collection" : "no entries sampled"}
      end
      check_hash_entries(entries, expected.args[0], expected.args[1])
    end

    private def nominal_container_status(sample : SampleNode, expected : IR::Type::Nominal) : Tuple(String, String?)
      return {"violated", "expected #{expected.name} but observed #{sample.class_name}"} unless nominal_matches?(sample.class_name, expected)
      return {"observed_matches", nil} if expected.args.empty?
      {"unsupported", "custom collection #{sample.class_name} is checked by class only"}
    end

    private def check_elements(elements : Array(SampleNode), expected : IR::Type) : Tuple(String, String?)
      observed_classes = [] of String
      elements.each_with_index do |element, index|
        if element.kind
          status, detail = container_status(element, expected)
          return {"violated", "element #{index}: #{detail}"} if status == "violated"
          observed_classes << element.class_name
        else
          observed_classes << element.class_name
          unless class_matches?(element.class_name, expected)
            return {"violated", "element #{index}: #{element.class_name} is not #{expected.to_lean}"}
          end
        end
      end
      narrower?(expected, observed_classes) ? {"narrower", nil} : {"observed_matches", nil}
    end

    private def check_hash_entries(entries : Array(SampleEntry), key_type : IR::Type, value_type : IR::Type) : Tuple(String, String?)
      observed_keys = [] of String
      observed_values = [] of String
      entries.each_with_index do |entry, index|
        failure = check_hash_side(entry.key, key_type, index, "key", observed_keys)
        return failure if failure
        failure = check_hash_side(entry.value, value_type, index, "value", observed_values)
        return failure if failure
      end
      narrower = narrower?(key_type, observed_keys) || narrower?(value_type, observed_values)
      narrower ? {"narrower", nil} : {"observed_matches", nil}
    end

    private def check_hash_side(
      node : SampleNode,
      expected : IR::Type,
      index : Int32,
      label : String,
      observed : Array(String),
    ) : Tuple(String, String?)?
      if node.kind
        status, detail = container_status(node, expected)
        return {"violated", "#{label} #{index}: #{detail}"} if status == "violated"
        observed << node.class_name
      else
        observed << node.class_name
        unless class_matches?(node.class_name, expected)
          return {"violated", "#{label} #{index}: #{node.class_name} is not #{expected.to_lean}"}
        end
      end
      nil
    end
  end
end
