require "./ir"
require "./contracts"
require "./premises"
require "./diagnostics"
require "./coverage"
require "./corpus"
require "./certificate"
require "./backends/lean4/emitter"
require "./frontends/crystal"
require "./frontends/ruby"

module Tartan
  module CLI
    EXIT_OK       = 0
    EXIT_REFUTED  = 1
    EXIT_ERROR    = 2
    EXIT_COVERAGE = 4
    # Undischarged premises under `--strict` or above `--max-hypotheses`.
    EXIT_UNPROVEN_ASSUMPTIONS = 3

    USAGE = <<-TEXT
      Usage: tartan <command> [options]

      Commands:
        verify   Verify type obligations and print diagnostics
        ir       Translate a Crystal file into canonical IR JSON
        coverage Report how much of a Crystal file is covered
        corpus   Prove the soundness corpus and compare with expectations
        cert     Write or re-check a certificate bundle
        premises Check the open premises against a running program
        lean     Emit a Lean module from method JSON
        server   Start the JSON-RPC server (not implemented)
        cache    Inspect and trim the proof cache
        doctor   Check local toolchain
        --version, -v
        --help, -h

      Exit codes:
        0  Success
        1  Type soundness violation
        2  Execution, parse, or toolchain error
      TEXT

    VERIFY_USAGE = <<-TEXT
      Usage: tartan verify <method.json> [options]

      Emit a Lean theorem for a canonical IR method, compile it with
      `lake env lean`, and report diagnostics.

      Options:
        --format FORMAT        text or json (default: text)
        --strict               Exit 3 when premises are left undischarged
        --deny-assumptions     Same as --strict
        --max-hypotheses N     Exit 3 when more than N premises stay open
        --declarations PATH    Read declared signatures from PATH, `-` for stdin
        -h, --help             Show this help

      Use `-` as the input path to read the payload from stdin.  A `.cr` or
      `.rb` path is translated first and every method is verified; text mode
      prints one block per method and json mode one object per line.

      Exit codes: 0 proven or conditional, 1 refuted, 2 execution limit,
      3 undischarged premises under a strict flag.
      TEXT

    LEAN_USAGE = <<-TEXT
      Usage: tartan lean <method.json> [options]

      Emit a Lean 4 module for a canonical IR method payload.

      Options:
        -o PATH, --output PATH   Write the module to PATH instead of stdout
        --check                  Compile the module with `lake env lean`
        -h, --help               Show this help

      Use `-` as the input path to read the payload from stdin.
      TEXT

    # Parsed options for the `verify` command.
    class VerifyOptions
      property input : String?
      property format : String = "text"
      property? strict = false
      property max_hypotheses : Int32?
      property declarations : String?
    end

    IR_USAGE = <<-TEXT
      Usage: tartan ir <file.cr> [options]

      Translate a Crystal source file into canonical IR method payloads and
      print them as a JSON array.

      Options:
        -o PATH, --output PATH   Write the JSON to PATH instead of stdout
        --declarations PATH      Read declared signatures from PATH, `-` for stdin
        -h, --help               Show this help

      Constructs outside the supported subset are reported on stderr as
      cutoffs and make the command exit 2, so partial translations cannot be
      mistaken for complete ones.
      TEXT

    # Parsed options for the `ir` command.
    class IrOptions
      property input : String?
      property output : String?
      property declarations : String?
    end

    COVERAGE_USAGE = <<-TEXT
      Usage: tartan coverage <path>... [options]

      Translate and prove every method under the given files or directories, and
      report how they split between proven, conditional, refuted and cut off.  A
      file is proved with one Lean run; if that run fails, its methods are proved
      one by one so every diagnostic lands on the method it belongs to.

      Options:
        --format FORMAT              text or json (default: text)
        --write-baseline PATH        Store the report as the baseline to compare against
        --baseline PATH              Fail when the run is worse than the baseline
        --min-effective-ratio R      Fail when (proven + conditional) / total is below R
        --max-refuted N              Fail when more than N methods are refuted
        --timeout SECONDS            Wall-clock cap for one Lean run (default: 120 for a
                                     file, 60 for a single method)
        --declarations PATH          Read declared signatures from PATH, `-` for stdin
        -h, --help                   Show this help

      The report and the baseline are the same JSON document (schema 3), so
      --write-baseline stores exactly what --format json prints.

      Exits 0 when the run met every gate, 2 on a parse, IO or toolchain error and
      4 when a coverage gate failed.  A refuted method alone is not a gate.
      TEXT

    DEFAULT_CORPUS_DIR = "corpus/crystal"

    CORPUS_USAGE = <<-TEXT
      Usage: tartan corpus [directory]

      Translates every `.cr` file in the directory, proves each method through
      Lean, and compares the result with the `# expect: <verdict>` line at the
      top of the file.  Verdicts are proven, unproven, cutoff and error.

      Options:
        -h, --help        Show this help

      Exits 0 when every file matches its expectation and 1 when one does not.
      TEXT

    # Parsed options for the `coverage` command.
    class CoverageOptions
      property inputs = [] of String
      property format : String = "text"
      property baseline_path : String?
      property write_baseline_path : String?
      property min_effective_ratio : Float64?
      property max_refuted : Int32?
      property timeout : Float64?
      property declarations : String?
    end

    CERT_USAGE = <<-TEXT
      Usage: tartan cert <method.json> [options]
             tartan cert --check <bundle|cert-id>

      Verify a canonical IR method and write a certificate bundle, or re-check
      an existing bundle without trusting the tool that produced it.

      A bundle is three files under <store>/<cert_id>: manifest.json, ir.json
      and Module.lean.  The id hashes semantic inputs only, so a patch release
      or a moved file does not change it.

      Options:
        --cert-dir DIR  Write the bundle under DIR instead of the XDG cache
        --check      Re-check a bundle: recompute the id, re-emit the module
                     from the stored IR and compile it again
        -h, --help   Show this help

      Use `-` as the input path to read the payload from stdin.

      Exit codes: 0 proven or conditional, 1 refuted or a bundle that does not
      check out, 2 execution limit.
      TEXT

    # Parsed options for the `cert` command.
    class CertOptions
      property input : String?
      property output : String?
      property? check = false
    end

    CACHE_USAGE = <<-TEXT
      Usage: tartan cache <stats|prune> [options]

      Inspect and trim the proof cache.  A certificate bundle lives in its own
      store and is never touched by prune.

      Commands:
        stats   Report the entry count, total size and oldest entry
        prune   Remove entries; removes nothing unless a limit is given

      Options:
        --older-than DAYS   Remove entries last written more than DAYS ago
        --max-size SIZE     Remove the oldest entries until the cache is at most
                            SIZE bytes; K, M and G suffixes are 1024-based
        -h, --help          Show this help

      Exit codes: 0 success, 2 execution limit.
      TEXT

    # Parsed options for the `cache` command.
    class CacheOptions
      property older_than : Time::Span?
      property max_bytes : Int64?
    end

    # Parsed options for the `premises` command.
    class PremisesOptions
      property input : String?
      property ruby : String?
      property format : String = "text"
      property timeout : Float64?
    end

    PREMISES_USAGE = <<-TEXT
      Usage: tartan premises <source.rb> [options]

      Translate a Ruby file, then check the premises it left open against the
      values the program actually has.  A premise is a claim the frontend could
      not prove, such as "this constant holds an Int".  Checking it turns an
      assumption into a fact or into a counterexample.

      Options:
        --ruby PATH         Interpreter to run the checks with (default: ruby on PATH)
        --format FORMAT     text or json (default: text)
        --timeout SECONDS   Give up after this long (default: 60)
        -h, --help          Show this help

      Only constant premises are checked: a constant exists once the file is
      loaded, while a call premise would need a receiver and arguments.

      Exit codes: 0 every checked premise held, 1 a premise was violated,
      2 execution limit.
      TEXT

    # Parsed options for the `lean` command.
    class LeanOptions
      property input : String?
      property output : String?
      property? check = false
    end

    def self.run(argv : Array(String), output : IO = STDOUT, error : IO = STDERR, input : IO = STDIN) : Int32
      case argv.first?
      when nil
        usage_error(error)
      when "--help", "-h", "help"
        output.print USAGE
        EXIT_OK
      when "--version", "-v"
        output.puts "tartan #{Tartan::VERSION}"
        EXIT_OK
      else
        dispatch(argv, output, error, input)
      end
    end

    private def self.dispatch(argv : Array(String), output : IO, error : IO, input : IO) : Int32
      case argv.first
      when "doctor"   then doctor(output)
      when "lean"     then lean(argv[1..], output, error, input)
      when "verify"   then verify(argv[1..], output, error, input)
      when "ir"       then ir(argv[1..], output, error, input)
      when "coverage" then coverage(argv[1..], output, error, input)
      when "corpus"   then corpus(argv[1..], output, error)
      when "cert"     then cert(argv[1..], output, error, input)
      when "premises" then premises(argv[1..], output, error)
      when "server"   then not_implemented(argv.first, error)
      when "cache"    then cache(argv[1..], output, error)
      else                 unknown_command(argv.first, error)
      end
    end

    private def self.ir(args : Array(String), output : IO, error : IO, input : IO) : Int32
      options = IrOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        value = ir_option_value(arg, args, index)
        code = parse_ir_option(arg, value, options, output, error)
        return code if code
        index += value ? 2 : 1
      end
      run_ir(options, output, error, input)
    end

    # Options that consume the following argument.
    private def self.ir_option_value(arg : String, args : Array(String), index : Int32) : String?
      return unless arg == "--output" || arg == "-o" || arg == "--declarations"
      args[index + 1]?
    end

    private def self.parse_ir_option(
      arg : String,
      value : String?,
      options : IrOptions,
      output : IO,
      error : IO,
    ) : Int32?
      case arg
      when "--help", "-h"
        output.print IR_USAGE
        return EXIT_OK
      when "--output", "-o"
        return ir_error(error, "--output requires a value") unless value
        options.output = value
      when "--declarations"
        return ir_error(error, "--declarations requires a value") unless value
        options.declarations = value
      else
        return parse_ir_positional(arg, options, error)
      end
      nil
    end

    private def self.parse_ir_positional(arg : String, options : IrOptions, error : IO) : Int32?
      return ir_error(error, "unknown option #{arg}") if arg.starts_with?('-')
      return ir_error(error, "expected one input path") if options.input
      options.input = arg
      nil
    end

    private def self.run_ir(options : IrOptions, output : IO, error : IO, input_io : IO) : Int32
      input = options.input
      return ir_error(error, "missing input path") unless input
      result = translate_file(input, declarations(options.declarations, input_io))
      report_unused_declarations(result, error)
      report_cutoffs(result.cutoffs, result.file_cutoffs, error)
      write_ir(result, options.output, output)
      result.cutoffs.empty? && result.file_cutoffs.empty? ? EXIT_OK : EXIT_ERROR
    rescue ex
      ir_error(error, frontend_failure(ex))
    end

    # Picks the frontend from the file extension.  A source file is a source
    # file: the command names the path, not the language.
    private def self.translate_file(
      path : String,
      declarations : Contracts::Declarations::Set? = nil,
    ) : Frontends::Syntax::Result
      return Frontends::Ruby::Frontend.translate_file(path, declarations) if path.ends_with?(".rb")
      Frontends::Crystal::Frontend.translate_file(path, declarations)
    end

    # Declared signatures are optional: without them a language with no
    # annotations has nothing to prove against and every goal is inferred from
    # the body.
    private def self.declarations(path : String?, input : IO = STDIN) : Contracts::Declarations::Set?
      return unless path
      # `-` reads the document from stdin, so a producer can pipe it in.
      return Contracts::Declarations.from_json(input.gets_to_end) if path == "-"
      Contracts::Declarations.load(path)
    end

    # `-` is stdin, so a document can be piped instead of written to a file.
    private def self.read_payload(path : String, input : IO = STDIN) : String
      path == "-" ? input.gets_to_end : File.read(path)
    end

    # One message for every failure a source run can hit, so the rescue list
    # stays out of the command bodies.
    private def self.frontend_failure(ex : Exception) : String
      case ex
      when Frontends::Syntax::Unsupported   then ex.message || "unsupported construct"
      when Frontends::Syntax::ParseError    then ex.message || "parse error"
      when Frontends::Syntax::InternalError then ex.message || "internal error"
      when Contracts::Error                 then ex.message || "contract manifest error"
      when IO::Error                        then ex.message || "io error"
      else                                       ex.message || "error"
      end
    end

    private def self.write_ir(result : Frontends::Syntax::Result, path : String?, output : IO) : Nil
      json = String.build do |io|
        io << '['
        result.methods.each_with_index do |method, index|
          io << ',' if index > 0
          io << method.canonical_json
        end
        io << ']'
      end
      if path
        File.write(path, json + "\n")
      else
        output.puts json
      end
    end

    # A declarations document may cover several files, so a signature this run
    # did not use is a warning.  It never changes the verdict or the exit code.
    private def self.report_unused_declarations(
      result : Frontends::Syntax::Result,
      error : IO,
    ) : Nil
      result.unused_declarations.each do |signature|
        error.puts "tartan: warning: declaration for #{signature.symbol} was not used"
      end
    end

    private def self.report_cutoffs(
      cutoffs : Array(IR::CutoffEvent),
      file_cutoffs : Array(IR::CutoffEvent),
      error : IO,
      label : String = "tartan ir",
    ) : Nil
      (cutoffs + file_cutoffs).each do |cutoff|
        error.puts "#{label}: #{cutoff.reason.to_token}: #{cutoff.symbol}: #{cutoff.message}"
      end
    end

    private def self.corpus(args : Array(String), output : IO, error : IO) : Int32
      if args.includes?("--help") || args.includes?("-h")
        output.print CORPUS_USAGE
        return EXIT_OK
      end
      dir = args.first? || DEFAULT_CORPUS_DIR
      outcomes = Corpus.run(dir)
      return corpus_error(error, "no corpus files in #{dir}") if outcomes.empty?
      outcomes.each { |outcome| output.puts outcome }
      failed = outcomes.count { |outcome| !outcome.ok? }
      output.puts "#{outcomes.size - failed}/#{outcomes.size} corpus files match"
      failed.zero? ? EXIT_OK : EXIT_REFUTED
    end

    private def self.cert(args : Array(String), output : IO, error : IO, input_io : IO) : Int32
      options = CertOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        value = arg == "--cert-dir" ? args[index + 1]? : nil
        code = parse_cert_option(arg, value, options, output, error)
        return code if code
        index += value ? 2 : 1
      end
      run_cert(options, output, error, input_io)
    end

    private def self.parse_cert_option(
      arg : String,
      value : String?,
      options : CertOptions,
      output : IO,
      error : IO,
    ) : Int32?
      case arg
      when "--help", "-h"
        output.print CERT_USAGE
        return EXIT_OK
      when "--check"
        options.check = true
      when "--cert-dir"
        return cert_out_option(value, options, error)
      else
        return cert_error(error, "unknown option #{arg}") if arg.starts_with?('-') && arg != "-"
        return cert_error(error, "expected one input path") if options.input
        options.input = arg
      end
      nil
    end

    private def self.cert_out_option(value : String?, options : CertOptions, error : IO) : Int32?
      return cert_error(error, "--cert-dir requires a directory") unless value
      options.output = value
      nil
    end

    private def self.run_cert(options : CertOptions, output : IO, error : IO, input_io : IO) : Int32
      input = options.input
      return cert_error(error, "missing input path") unless input
      return check_cert(input, output, error) if options.check?
      write_cert(input, options, output, error, input_io)
    rescue ex
      cert_error(error, ex.message || ex.class.name)
    end

    private def self.write_cert(path : String, options : CertOptions, output : IO, error : IO, input_io : IO) : Int32
      payload = read_payload(path, input_io)
      method = cert_method(payload, error)
      return EXIT_ERROR unless method
      # Emission runs first so an emitter limit is reported on machines that do
      # not have Lean installed.
      lean, refute = emit_for_cert(method)
      lake = Process.find_executable("lake")
      return cert_error(error, "lake not found on PATH") unless lake
      report, bundle = Certificate.certify(method, lake, ".", lean_project_dir, lean, refute)
      # Nothing proved means nothing to certify: a bundle whose theorem says
      # `top <: top` is evidence of nothing at all.
      if report.verdict.cutoff?
        output.puts "verdict     #{report.verdict.to_token}"
        report.diagnostics.each { |diagnostic| output.puts "diagnostic  #{diagnostic.code}: #{diagnostic.message}" }
        return report.exit_code
      end
      dir = Certificate::Store.write(bundle, options.output || Certificate::Store.default_root)
      print_certificate(report, bundle, dir, output)
      report.exit_code
    end

    # `tartan ir FILE` prints a list of methods.  A certificate covers one of
    # them, and choosing one for the caller would certify a method it did not
    # name, so the list is refused rather than read as a method.
    private def self.cert_method(payload : String, error : IO) : IR::Method?
      document = begin
        JSON.parse(payload)
      rescue JSON::ParseException
        cert_error(error, "cannot parse the method payload")
        return
      end
      if list = document.as_a?
        count = list.size
        cert_error(error, "the payload holds #{count} method#{count == 1 ? "" : "s"}; a certificate covers one")
        return
      end
      IR::Serializer.load_method(payload)
    end

    # A pair the emitter cannot prove is either a refutation or an execution
    # limit. Only a pair of different primitive types is known to be false, so
    # only that pair is emitted as a counterexample; everything else keeps the
    # honest "cannot emit a proof" error.
    private def self.emit_for_cert(method : IR::Method) : Tuple(String, Bool)
      emitter = Backends::Lean4::Emitter.new
      {emitter.emit(method), false}
    rescue ex : Backends::Lean4::Emitter::UnsupportedSubtyping
      raise ex unless Certificate.refutable?(method.body.static_type, method.return_type)
      {Backends::Lean4::Emitter.new.emit_refutation(method), true}
    end

    private def self.print_certificate(
      report : Diagnostics::Report,
      bundle : Certificate::Bundle,
      dir : String,
      output : IO,
    ) : Nil
      open = report.hypotheses.size
      output.puts "certificate #{bundle.cert_id}"
      output.puts "verdict     #{report.verdict.to_token} (#{open} open premise#{open == 1 ? "" : "s"})"
      bundle.manifest.axioms.each { |axiom| output.puts "axiom       #{axiom}" }
      output.puts "bundle      #{dir}"
    end

    private def self.check_cert(input : String, output : IO, error : IO) : Int32
      dir = File.directory?(input) ? input : File.join(Certificate::Store.default_root, input)
      return cert_error(error, "no bundle at #{dir}") unless File.directory?(dir)
      checker = Certificate::Checker.new(dir, Process.find_executable("lake"))
      return cert_ok(dir, output) if checker.check
      checker.problems.each { |problem| error.puts "tartan cert: #{problem}" }
      EXIT_REFUTED
    end

    private def self.cert_ok(dir : String, output : IO) : Int32
      output.puts "certificate #{File.basename(dir)} checks out"
      EXIT_OK
    end

    private def self.cert_error(error : IO, message : String) : Int32
      error.puts "tartan cert: #{message}"
      EXIT_ERROR
    end

    private def self.corpus_error(error : IO, message : String) : Int32
      error.puts "tartan corpus: #{message}"
      EXIT_ERROR
    end

    private def self.ir_error(error : IO, message : String) : Int32
      error.puts "tartan ir: #{message}"
      EXIT_ERROR
    end

    private def self.premises(args : Array(String), output : IO, error : IO) : Int32
      options = PremisesOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        case arg
        when "--help", "-h"
          output.print PREMISES_USAGE
          return EXIT_OK
        when "--ruby", "--format", "--timeout"
          index += 1
          return premises_error(error, "#{arg} requires a value") if index >= args.size
          code = premises_option(arg, args[index], options, error)
          return code if code
        else
          code = premises_positional(arg, options, error)
          return code if code
        end
        index += 1
      end
      run_premises(options, output, error)
    end

    private def self.premises_positional(arg : String, options : PremisesOptions, error : IO) : Int32?
      return premises_error(error, "unknown option #{arg}") if arg.starts_with?('-')
      return premises_error(error, "expected one input path") if options.input
      options.input = arg
      nil
    end

    private def self.premises_option(arg : String, value : String, options : PremisesOptions, error : IO) : Int32?
      case arg
      when "--ruby"   then options.ruby = value
      when "--format" then options.format = value
      when "--timeout"
        seconds = value.to_f?
        return premises_number(error, arg, value) unless seconds
        options.timeout = seconds
      end
      nil
    end

    private def self.premises_number(error : IO, option : String, value : String) : Int32
      premises_error(error, "#{option} requires a number, got #{value}")
    end

    private def self.run_premises(options : PremisesOptions, output : IO, error : IO) : Int32
      input = options.input
      return premises_error(error, "missing input path") unless input
      format = options.format
      return premises_error(error, "unknown format #{format}") unless {"text", "json"}.includes?(format)

      result = translate_file(input)
      report_cutoffs(result.cutoffs, result.file_cutoffs, error, "tartan premises")
      if result.premises.empty?
        # An empty answer is still an answer: a consumer reading the JSON stream
        # must not have to parse prose to learn there was nothing to check.
        output.puts(format == "json" ? premises_json_empty(input) : "tartan premises: no open premises in #{input}")
        return EXIT_OK
      end

      ruby = options.ruby || Process.find_executable("ruby")
      return premises_error(error, "ruby not found on PATH") unless ruby

      seconds = options.timeout
      span = seconds ? seconds.seconds : Premises::Runner::DEFAULT_TIMEOUT
      report = Premises::Runner.check(input, result.premises, ruby, span)
      return premises_error(error, premises_failure(report)) unless report.status.zero?

      output.puts(format == "json" ? premises_json(input, report) : premises_text(report))
      report.violated.empty? ? EXIT_OK : EXIT_REFUTED
    rescue ex
      premises_error(error, frontend_failure(ex))
    end

    private def self.premises_failure(report : Premises::Runner::Report) : String
      detail = report.error.lines.last? || report.output.lines.last? || "no output"
      "the checked program failed (#{report.status}): #{detail.strip}"
    end

    private def self.premises_text(report : Premises::Runner::Report) : String
      String.build do |io|
        report.checks.each do |check|
          io << check.premise.qualified.ljust(32) << ' '
          io << check.premise.type_name.ljust(26) << ' '
          io << check.outcome.to_token
          io << " (#{check.actual})" unless check.actual.empty?
          io << '\n'
        end
        counts = report.checks.map(&.outcome.to_token).tally
        io << report.checks.size << " premises: "
        io << counts.map { |token, count| "#{count} #{token}" }.join(", ")
      end
    end

    private def self.premises_json_empty(input : String) : String
      %({"file":#{input.inspect},"violated":0,"premises":[]})
    end

    private def self.premises_json(input : String, report : Premises::Runner::Report) : String
      JSON.build do |json|
        json.object do
          json.field "file", input
          json.field "violated", report.violated.size
          json.field "premises" do
            json.array { report.checks.each(&.to_json(json)) }
          end
        end
      end
    end

    private def self.premises_error(error : IO, message : String) : Int32
      error.puts "tartan premises: #{message}"
      EXIT_ERROR
    end

    private def self.coverage(args : Array(String), output : IO, error : IO, input : IO) : Int32
      options = CoverageOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        case arg
        when "--help", "-h"
          output.print COVERAGE_USAGE
          return EXIT_OK
        when "--format", "--write-baseline", "--baseline", "--min-effective-ratio", "--max-refuted", "--timeout", "--declarations"
          index += 1
          return coverage_error(error, "#{arg} requires a value") if index >= args.size
          code = coverage_option(arg, args[index], options, error)
          return code if code
        else
          return coverage_error(error, "unknown option #{arg}") if arg.starts_with?('-')
          options.inputs << arg
        end
        index += 1
      end
      run_coverage(options, output, error, input)
    end

    private def self.coverage_option(arg : String, value : String, options : CoverageOptions, error : IO) : Int32?
      case arg
      when "--format"
        options.format = value
      when "--write-baseline"
        options.write_baseline_path = value
      when "--baseline"
        options.baseline_path = value
      when "--min-effective-ratio"
        options.min_effective_ratio = value.to_f? || coverage_number(error, arg, value)
      when "--max-refuted"
        options.max_refuted = value.to_i? || coverage_number(error, arg, value)
      when "--timeout"
        options.timeout = value.to_f? || coverage_number(error, arg, value)
      when "--declarations"
        options.declarations = value
      end
      nil
    end

    private def self.coverage_number(error : IO, option : String, value : String) : Nil
      coverage_error(error, "#{option} requires a number, got #{value}")
    end

    private def self.run_coverage(options : CoverageOptions, output : IO, error : IO, input_io : IO) : Int32
      return coverage_error(error, "missing input path") if options.inputs.empty?
      format = options.format
      return coverage_error(error, "unknown format #{format}") unless {"text", "json"}.includes?(format)

      lake = Process.find_executable("lake")
      return coverage_error(error, "lake not found on PATH") unless lake

      files = expansion(options.inputs)
      return coverage_error(error, "no .cr files found") if files.empty?

      report = coverage_report(files, lake, Coverage::Timeouts.of(options.timeout), declarations(options.declarations, input_io))

      if path = options.write_baseline_path
        write_baseline(path, report, output)
        return EXIT_OK
      end

      output.puts(format == "json" ? report.to_json : report.to_text(options.inputs.join(" ")))
      coverage_gate(options, report, error)
    rescue ex
      coverage_error(error, frontend_failure(ex))
    end

    # Translates and proves every file, then folds the verdicts into one report.
    private def self.coverage_report(
      files : Array(String),
      lake : String,
      timeouts : Coverage::Timeouts,
      declarations : Contracts::Declarations::Set? = nil,
    ) : Coverage::Report
      entries = [] of Coverage::Entry
      events = [] of IR::CutoffEvent
      file_events = [] of IR::CutoffEvent
      verifier = Coverage::BatchVerifier.new(lake)
      files.each do |file|
        label = coverage_label(file)
        result = translate_file(file, declarations)
        entries.concat(verifier.verify(label, result.methods, result.cutoffs, timeouts))
        events.concat(result.cutoffs)
        file_events.concat(result.file_cutoffs)
      end
      Coverage::Report.new(entries, events, file_events)
    end

    private def self.write_baseline(path : String, report : Coverage::Report, output : IO) : Nil
      directory = File.dirname(path)
      Dir.mkdir_p(directory) unless directory.empty? || Dir.exists?(directory)
      File.write(path, report.to_pretty_json + "\n")
      output.puts "Wrote coverage baseline to #{path}"
    end

    # Every input path becomes one label per file: directories expand, files are
    # kept as given.  Paths are relative to the working directory so a baseline
    # is portable and diffable.
    private def self.expansion(inputs : Array(String)) : Array(String)
      inputs.flat_map do |input|
        if File.directory?(input)
          Dir.glob(File.join(input, "**", "*.{cr,rb}"))
        elsif File.file?(input)
          [input]
        else
          [] of String
        end
      end.sort!
    end

    private def self.coverage_label(file : String) : String
      root = Dir.current
      file.starts_with?(root + "/") ? file[(root.size + 1)..] : file
    end

    private def self.coverage_gate(options : CoverageOptions, report : Coverage::Report, error : IO) : Int32
      failed = coverage_thresholds(options, report, error)
      if path = options.baseline_path
        return coverage_error(error, "baseline file not found: #{path}") unless File.exists?(path)
        failed = coverage_baseline(path, report, error) || failed
      end
      failed ? EXIT_COVERAGE : EXIT_OK
    end

    private def self.coverage_thresholds(options : CoverageOptions, report : Coverage::Report, error : IO) : Bool
      failed = false
      if max = options.max_refuted
        if report.refuted > max
          error.puts "tartan coverage: #{report.refuted} refuted methods exceed --max-refuted #{max}"
          failed = true
        end
      end
      if min = options.min_effective_ratio
        if report.effective_proven_ratio + 1e-6 < min
          error.puts "tartan coverage: effective ratio #{report.effective_proven_ratio} is below --min-effective-ratio #{min}"
          failed = true
        end
      end
      failed
    end

    private def self.coverage_baseline(path : String, report : Coverage::Report, error : IO) : Bool
      diff = Coverage::Differ.compare(Coverage::Report.from_json(File.read(path)), report)
      diff.notes.each { |note| error.puts "tartan coverage: note: #{note}" }
      return false if diff.passed?
      error.puts "tartan coverage: regression against #{path}"
      diff.regressions.each { |regression| error.puts "  #{regression}" }
      true
    end

    private def self.coverage_error(error : IO, message : String) : Int32
      error.puts "tartan coverage: #{message}"
      EXIT_ERROR
    end

    private def self.verify(args : Array(String), output : IO, error : IO, input_io : IO) : Int32
      options = VerifyOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        value = verify_option_value(arg, args, index)
        code = parse_verify_option(arg, value, options, output, error)
        return code if code
        index += value ? 2 : 1
      end
      run_verify(options, output, error, input_io)
    end

    # Options that consume the following argument.
    private def self.verify_option_value(arg : String, args : Array(String), index : Int32) : String?
      return unless arg == "--format" || arg == "--max-hypotheses" || arg == "--declarations"
      args[index + 1]?
    end

    private def self.parse_verify_option(
      arg : String,
      value : String?,
      options : VerifyOptions,
      output : IO,
      error : IO,
    ) : Int32?
      case arg
      when "--help", "-h"
        output.print VERIFY_USAGE
        return EXIT_OK
      when "--strict", "--deny-assumptions"
        options.strict = true
      when "--format", "--max-hypotheses", "--declarations"
        return parse_verify_value_option(arg, value, options, error)
      else
        return parse_verify_positional(arg, options, error)
      end
      nil
    end

    private def self.parse_verify_value_option(
      arg : String,
      value : String?,
      options : VerifyOptions,
      error : IO,
    ) : Int32?
      return verify_error(error, "#{arg} requires a value") unless value
      if arg == "--format"
        options.format = value
        return
      end
      if arg == "--declarations"
        options.declarations = value
        return
      end
      limit = value.to_i?
      return verify_error(error, "--max-hypotheses expects a number") unless limit
      options.max_hypotheses = limit
      nil
    end

    private def self.parse_verify_positional(arg : String, options : VerifyOptions, error : IO) : Int32?
      return verify_error(error, "unknown option #{arg}") if arg.starts_with?('-') && arg != "-"
      return verify_error(error, "expected one input path") if options.input
      options.input = arg
      nil
    end

    private def self.run_verify(options : VerifyOptions, output : IO, error : IO, input_io : IO) : Int32
      format = options.format
      input = options.input
      return verify_error(error, "missing input path") unless input
      return verify_error(error, "unknown format #{format}") unless format == "text" || format == "json"
      verify_payload(input, options, output, error, input_io)
    rescue ex
      verify_failure(ex, options.format, output)
    end

    private def self.verify_payload(input : String, options : VerifyOptions, output : IO, error : IO, input_io : IO) : Int32
      return verify_source(input, options, output, error, input_io) if input != "-" && source?(input)
      payload = read_payload(input, input_io)
      method = IR::Serializer.load_method(payload)
      # Emission runs before the toolchain lookup so an emitter limitation is
      # reported as such even on a machine without Lean.
      begin
        lean = Backends::Lean4::Emitter.new.emit(method)
        check_verify(method, lean, options, output)
      rescue ex : Backends::Lean4::Emitter::UnsupportedSubtyping
        raise ex unless Certificate.refutable?(method.body.static_type, method.return_type)
        emit_refuted(method, ex, options.format, output)
      end
    end

    private def self.source?(input : String) : Bool
      File.file?(input) && (input.ends_with?(".cr") || input.ends_with?(".rb"))
    end

    # Every method of a source file, reported one report per method.  The exit
    # code is the worst verdict: a refutation outranks a limit, which outranks
    # undischarged premises.
    private def self.verify_source(path : String, options : VerifyOptions, output : IO, error : IO, input_io : IO) : Int32
      result = translate_file(path, declarations(options.declarations, input_io))
      report_unused_declarations(result, error)
      # The toolchain is looked up per method, so a refutable obligation is
      # reported without Lean and a file of cutoffs needs none at all.
      reports = verify_methods(result.methods, options, Process.find_executable("lake"), output)
      report_cutoffs(result.cutoffs, result.file_cutoffs, error, "tartan verify")
      # A source run answers to the same strict policy as an IR payload, which
      # the report's own exit code does not carry.
      worst = reports.max_of? { |report| strict_exit(report, options) || report.exit_code }
      return worst if worst
      result.cutoffs.empty? && result.file_cutoffs.empty? ? EXIT_OK : EXIT_ERROR
    end

    private def self.verify_methods(
      methods : Array(IR::Method),
      options : VerifyOptions,
      lake : String?,
      output : IO,
    ) : Array(Diagnostics::Report)
      methods.compact_map do |method|
        output.puts "#{method.symbol}:" if options.format == "text"
        verify_method(method, options, lake, output)
      end
    end

    private def self.verify_method(
      method : IR::Method,
      options : VerifyOptions,
      lake : String?,
      output : IO,
    ) : Diagnostics::Report
      lean = Backends::Lean4::Emitter.new.emit(method)
      report = lake ? Diagnostics::Verifier.verify(method, lake, lean_project_dir, lean) : toolchain_report
      print_report(report, options.format, output)
      report
    rescue ex : Backends::Lean4::Emitter::UnsupportedSubtyping
      # A refutation is a verdict TARTAN can state; an obligation the emitter
      # cannot write a proof for is a limit of this method.  Neither is a reason
      # to stop before the other methods of the file are looked at.
      report = if Certificate.refutable?(method.body.static_type, method.return_type)
                 refuted_report(method, ex)
               else
                 unsupported_report(method, ex)
               end
      print_report(report, options.format, output)
      report
    end

    # The obligation the emitter could not express, reported against the method
    # it belongs to so a file run continues and reaches the same verdict
    # `tartan coverage` would give that method.
    private def self.unsupported_report(method : IR::Method, ex : Exception) : Diagnostics::Report
      diagnostic = Diagnostics::Diagnostic.new(
        "tartan.unsupported_subtyping",
        "error",
        ex.message || "unsupported subtyping",
        method.span.try(&.file),
        method.span.try(&.start_line),
        method.span.try(&.start_column),
      )
      Diagnostics::Report.new([diagnostic], method.hypotheses, Diagnostics::Verdict::Cutoff)
    end

    # A false obligation needs no toolchain: two different primitive types are
    # disjoint in `Tartan.Subtype`, so no proof exists and Lean would reject the
    # module anyway.
    private def self.emit_refuted(method : IR::Method, ex : Exception, format : String, output : IO) : Int32
      report = refuted_report(method, ex)
      print_report(report, format, output)
      report.exit_code
    end

    # A false obligation is a verdict TARTAN can state without Lean: two
    # different primitive types are disjoint in `Tartan.Subtype`.
    private def self.refuted_report(method : IR::Method, ex : Exception) : Diagnostics::Report
      diagnostic = Diagnostics::Diagnostic.new(
        "tartan.refuted_obligation",
        "error",
        refutation_message(method, ex),
        method.span.try(&.file),
        method.span.try(&.start_line),
        method.span.try(&.start_column),
      )
      Diagnostics::Report.new([diagnostic], method.hypotheses, Diagnostics::Verdict::Refuted)
    end

    # Two different primitive types are disjoint, so the message can name the
    # reason instead of repeating the emitter's inability to prove it.
    private def self.refutation_message(method : IR::Method, ex : Exception) : String
      inferred = method.body.static_type.normalize.to_lean
      declared = method.return_type.normalize.to_lean
      return ex.message || "the inferred type is not below the declared type" if inferred == declared
      "#{inferred} is not below #{declared}: they are different primitive types, which are disjoint"
    end

    private def self.verify_failure(ex : Exception, format : String, output : IO) : Int32
      case ex
      when Backends::Lean4::Emitter::UnsupportedSubtyping
        emit_report("tartan.unsupported_subtyping", ex.message || "unsupported subtyping", format, output)
      when JSON::ParseException, ArgumentError
        emit_report("tartan.parse_error", ex.message || "invalid method payload", format, output)
      when IO::Error
        emit_report("tartan.io_error", ex.message || "input/output error", format, output)
      else
        emit_report("tartan.internal_error", ex.message || ex.class.name, format, output)
      end
    end

    private def self.check_verify(
      method : IR::Method,
      lean : String,
      options : VerifyOptions,
      output : IO,
    ) : Int32
      lake = Process.find_executable("lake")
      unless lake
        return emit_report("tartan.toolchain_error", "lake not found on PATH", options.format, output)
      end
      report = Diagnostics::Verifier.verify(method, lake, lean_project_dir, lean)
      print_report(report, options.format, output)
      strict_exit(report, options) || report.exit_code
    end

    # A conditional verdict is fine by default and a failure under a strict
    # flag, so the policy lives here rather than inside the report.
    private def self.strict_exit(report : Diagnostics::Report, options : VerifyOptions) : Int32?
      open = report.hypotheses.size
      return unless options.strict? || (limit = options.max_hypotheses)
      return if open.zero?
      return if limit && open <= limit
      EXIT_UNPROVEN_ASSUMPTIONS
    end

    private def self.toolchain_report : Diagnostics::Report
      Diagnostics::Report.new(
        [Diagnostics::Diagnostic.new("tartan.toolchain_error", "error", "lake not found on PATH")],
      )
    end

    private def self.emit_report(code : String, message : String, format : String, output : IO) : Int32
      report = Diagnostics::Report.new([Diagnostics::Diagnostic.new(code, "error", message)])
      print_report(report, format, output)
      report.exit_code
    end

    private def self.print_report(report : Diagnostics::Report, format : String, output : IO) : Nil
      if format == "json"
        output.puts report.to_json
      else
        output.print report.to_text
      end
    end

    private def self.verify_error(error : IO, message : String) : Int32
      error.puts "tartan verify: #{message}"
      EXIT_ERROR
    end

    private def self.usage_error(error : IO) : Int32
      error.print USAGE
      EXIT_ERROR
    end

    private def self.lean(args : Array(String), output : IO, error : IO, input_io : IO) : Int32
      options = LeanOptions.new
      index = 0
      while index < args.size
        case args[index]
        when "--help", "-h"
          output.print LEAN_USAGE
          return EXIT_OK
        when "--check"
          options.check = true
        when "--output", "-o"
          index += 1
          return lean_error(error, "--output requires a path") if index >= args.size
          options.output = args[index]
        else
          code = parse_lean_positional(args[index], options, error)
          return code if code
        end
        index += 1
      end
      run_lean(options, output, error, input_io)
    end

    private def self.parse_lean_positional(arg : String, options : LeanOptions, error : IO) : Int32?
      return lean_error(error, "unknown option #{arg}") if arg.starts_with?('-') && arg != "-"
      return lean_error(error, "expected one input path") if options.input
      options.input = arg
      nil
    end

    private def self.run_lean(options : LeanOptions, output : IO, error : IO, input_io : IO) : Int32
      input = options.input
      return lean_error(error, "missing input path") unless input
      payload = read_payload(input, input_io)
      method = IR::Serializer.load_method(payload)
      lean = Backends::Lean4::Emitter.new.emit(method)
      if path = options.output
        File.write(path, lean)
      else
        output.print lean
      end
      options.check? ? check_lean(lean, options.output, output, error) : EXIT_OK
    rescue ex
      lean_error(error, ex.message || ex.class.name)
    end

    private def self.check_lean(lean : String, path : String?, output : IO, error : IO) : Int32
      lake = Process.find_executable("lake")
      return lean_error(error, "lake not found on PATH") unless lake
      return run_lean_check(lake, path, output, error) if path

      status = EXIT_ERROR
      File.tempfile("tartan", ".lean") do |file|
        file.print lean
        file.flush
        status = run_lean_check(lake, file.path, output, error)
      end
      status
    end

    private def self.run_lean_check(lake : String, path : String, output : IO, error : IO) : Int32
      absolute = File.expand_path(path)
      result = Process.run(lake, ["env", "lean", absolute], output: output, error: error, chdir: lean_project_dir)
      result.success? ? EXIT_OK : EXIT_REFUTED
    end

    private def self.lean_project_dir : String
      return "." if File.exists?("lakefile.lean") || File.exists?("lakefile.toml")
      return "lean" if File.exists?(File.join("lean", "lakefile.lean"))
      "."
    end

    private def self.not_implemented(command : String, error : IO) : Int32
      error.puts "tartan #{command} is not implemented in v#{Tartan::VERSION}."
      EXIT_ERROR
    end

    private def self.unknown_command(command : String, error : IO) : Int32
      error.puts "Unknown command: #{command}\n"
      error.print USAGE
      EXIT_ERROR
    end

    private def self.lean_error(error : IO, message : String) : Int32
      error.puts "tartan lean: #{message}"
      EXIT_ERROR
    end

    private def self.cache(args : Array(String), output : IO, error : IO) : Int32
      command = args.first?
      return cache_error(error, "missing cache command") unless command
      if command == "--help" || command == "-h"
        output.print CACHE_USAGE
        return EXIT_OK
      end
      case command
      when "stats" then cache_stats(args[1..], output, error)
      when "prune" then cache_prune(args[1..], output, error)
      else              cache_error(error, "unknown cache command #{command}")
      end
    end

    private def self.cache_stats(args : Array(String), output : IO, error : IO) : Int32
      args.each do |arg|
        if arg == "--help" || arg == "-h"
          output.print CACHE_USAGE
          return EXIT_OK
        end
        return cache_error(error, "unknown option #{arg}")
      end
      stored = Cache.entries
      oldest = stored.first?
      output.puts "tartan cache stats"
      output.puts "  directory  #{Cache.dir}"
      output.puts "  entries    #{stored.size}"
      output.puts "  size       #{stored.sum(&.size)}"
      output.puts "  oldest     #{oldest ? oldest.modified.to_s : "-"}"
      EXIT_OK
    end

    private def self.cache_prune(args : Array(String), output : IO, error : IO) : Int32
      options = CacheOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        if arg == "--help" || arg == "-h"
          output.print CACHE_USAGE
          return EXIT_OK
        end
        code = parse_cache_prune_option(arg, args[index + 1]?, options, error)
        return code if code
        index += 2
      end
      removed = Cache.prune(options.older_than, options.max_bytes)
      output.puts "tartan cache prune"
      output.puts "  removed    #{removed.size}"
      output.puts "  freed      #{removed.sum(&.size)}"
      EXIT_OK
    end

    private def self.parse_cache_prune_option(
      arg : String,
      value : String?,
      options : CacheOptions,
      error : IO,
    ) : Int32?
      case arg
      when "--older-than"
        span = age_span(value)
        return cache_error(error, "--older-than requires a positive number of days") unless span
        options.older_than = span
      when "--max-size"
        bytes = value ? parse_size(value) : nil
        return cache_error(error, "--max-size requires a positive size") unless bytes
        options.max_bytes = bytes
      else
        return cache_error(error, "unknown option #{arg}")
      end
      nil
    end

    private def self.age_span(days : String?) : Time::Span?
      value = days.try(&.to_f?)
      return unless value && value > 0
      (value * 86400).seconds
    end

    private def self.parse_size(text : String) : Int64?
      match = /\A(\d+)([KkMmGg]?)\z/.match(text)
      return unless match
      number = match[1].to_i64?
      return unless number
      multiplier = case match[2].upcase
                   when "K" then 1024_i64
                   when "M" then 1024_i64 * 1024
                   when "G" then 1024_i64 * 1024 * 1024
                   else          1_i64
                   end
      number * multiplier
    end

    private def self.cache_error(error : IO, message : String) : Int32
      error.puts "tartan cache: #{message}"
      EXIT_ERROR
    end

    private def self.doctor(output : IO) : Int32
      output.puts "TARTAN doctor"
      output.puts "  crystal #{Crystal::VERSION} (#{Process.executable_path || "unknown"})"

      ok = true
      {"lean", "lake", "elan"}.each do |tool|
        path = Process.find_executable(tool)
        if path
          output.puts "  #{tool.ljust(7)} #{tool_version(path)} (#{path})"
        else
          output.puts "  #{tool.ljust(7)} missing"
          ok = false
        end
      end

      output.puts(ok ? "Toolchain OK." : "Toolchain incomplete.")
      ok ? EXIT_OK : EXIT_ERROR
    end

    private def self.tool_version(path : String) : String
      output = IO::Memory.new
      status = Process.run(path, ["--version"], output: output, error: output)
      return "unknown" unless status.success?

      output.to_s.lines.first?.to_s.strip
    rescue
      "unknown"
    end
  end
end
