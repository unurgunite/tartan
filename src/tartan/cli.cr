require "./ir"
require "./contracts"
require "./premises"
require "./premise_digest"
require "./diagnostics"
require "./coverage"
require "./report"
require "./signature_audit"
require "./corpus"
require "./certificate"
require "./backends/lean4/emitter"
require "./frontends"
require "./verify"
require "./callers"
require "./server"
require "./sarif"
require "./runtime"

module Tartan
  module CLI
    EXIT_OK       = 0
    EXIT_REFUTED  = 1
    EXIT_ERROR    = 2
    EXIT_COVERAGE = 4
    # Undischarged premises under `--strict` or above `--max-hypotheses`.
    EXIT_UNPROVEN_ASSUMPTIONS = 3
    # A valid certificate whose recorded trust base differs from the checkout.
    EXIT_STALE = 3

    USAGE = <<-TEXT
      Usage: tartan <command> [options]

      Commands:
        verify   Verify type obligations and print diagnostics
        ir       Translate a Crystal file into canonical IR JSON
        coverage Report how much of a Crystal file is covered
        report   Write one audit report for a tree in markdown, json or sarif
        signature-audit Find declared return types the body contradicts
        corpus   Prove the soundness corpus and compare with expectations
        cert     Write or re-check a certificate bundle
        premises Check the open premises against a running program
        premise-digests List active Ruby definitions and their Prism digests
        lean     Emit a Lean module from method JSON
        server   Serve verification over JSON-RPC on a unix socket
        c-audit  Audit CRuby C payload accesses for type checks
        c-verify Prove CRuby C length clamps against the CRuby model in Lean
        law      Prove or refute a law over the type algebra in Lean
        zjit-audit Audit ZJIT HIR dumps for type-rule mismatches
        yjit-audit Audit YJIT block logs for block-version mismatches
        yarv-audit Audit YARV bytecode against declarations
        declarations Convert RBS and Sorbet RBI into a declarations document
        callers  Check call sites against a declarations document
        runtime  Observe runtime argument and return classes and compare with types
        cache    Inspect and trim the proof cache
        doctor   Check local toolchain
        --version, -v
        --help, -h

      Exit codes:
        0  Success
        1  Type soundness violation or a failed check
        2  Execution, parse, or toolchain error
        3  Undischarged premises under a strict flag
        4  Coverage gate failed
      TEXT

    VERIFY_USAGE = <<-TEXT
      Usage: tartan verify <method.json> [options]

      Emit a Lean theorem for a canonical IR method, compile it with
      `lake env lean`, and report diagnostics.

      Options:
        --format FORMAT        text, json or sarif (default: text)
        --strict               Exit 3 when premises are left undischarged
        --deny-assumptions     Same as --strict
        --trust-gem-rbs        Mark external gem RBS signatures as verified
        --max-hypotheses N     Exit 3 when more than N premises stay open
        --declarations PATH    Read declared signatures from PATH, `-` for stdin
        --runtime-report PATH  Mark methods observed or unobserved from a runtime report
        -h, --help             Show this help

      Use `-` as the input path to read the payload from stdin.  A `.cr` or
      `.rb` path is translated first and every method is verified; text mode
      prints one block per method and json mode one object per line.  sarif
      writes one SARIF 2.1.0 log with the diagnostics and cutoffs of the run.

      Exit codes: 0 proven or conditional, 1 refuted, 2 execution limit,
      3 undischarged premises under a strict flag.
      TEXT

    LEAN_USAGE = <<-TEXT
      Usage: tartan lean <method.json> [options]

      Emit a Lean 4 module for a canonical IR method payload.

      Options:
        -o PATH, --output PATH   Write the module to PATH instead of stdout
        --check                  Compile the module with `lake env lean`
        --format FORMAT          text or json (default: text)
        -h, --help               Show this help

      Use `-` as the input path to read the payload from stdin.

      Exit codes: 0 success, 1 the module did not compile under --check,
      2 execution limit.
      TEXT

    # Parsed options for the `verify` command.
    class VerifyOptions
      property input : String?
      property format : String = "text"
      property? strict = false
      property? trust_gem_rbs = false
      property max_hypotheses : Int32?
      property declarations : String?
      property runtime_report : String?
      property observed : Set(String)?
    end

    IR_USAGE = <<-TEXT
      Usage: tartan ir <file.cr> [options]

      Translate a Crystal source file into canonical IR method payloads and
      print them as a JSON array.

      Options:
        -o PATH, --output PATH   Write the output to PATH instead of stdout
        --format FORMAT          json, text or sarif (default: json)
        --declarations PATH      Read declared signatures from PATH, `-` for stdin
        -h, --help               Show this help

      json prints the canonical method payloads, text prints one line per
      method, and sarif writes the cutoffs as a SARIF 2.1.0 log.

      Constructs outside the supported subset are reported as cutoffs and make
      the command exit 2, so partial translations cannot be mistaken for
      complete ones.

      Exit codes: 0 complete translation, 2 cutoffs or execution limit.
      TEXT

    # Parsed options for the `ir` command.
    class IrOptions
      property input : String?
      property output : String?
      property format : String = "json"
      property declarations : String?
    end

    COVERAGE_USAGE = <<-TEXT
      Usage: tartan coverage <path>... [options]

      Translate and prove every method under the given files or directories, and
      report how they split between proven, conditional, refuted and cut off.  A
      file is proved with one Lean run; if that run fails, its methods are proved
      one by one so every diagnostic lands on the method it belongs to.

      Options:
        --format FORMAT              text, json or sarif (default: text)
        --write-baseline PATH        Store the report as the baseline to compare against
        --baseline PATH              Fail when the run is worse than the baseline
        --min-effective-ratio R      Fail when (proven + conditional) / total is below R
        --max-refuted N              Fail when more than N methods are refuted
        --timeout SECONDS            Wall-clock cap for one Lean run (default: 120 for a
                                     file, 60 for a single method)
        --declarations PATH          Read declared signatures from PATH, `-` for stdin
        -h, --help                   Show this help

      The report and the baseline are the same JSON document (schema 4), so
      --write-baseline stores exactly what --format json prints.

      Exits 0 when the run met every gate, 2 on a parse, IO or toolchain error and
      4 when a coverage gate failed.  A refuted method alone is not a gate.
      TEXT

    # Parsed options for the `corpus` command.
    class CorpusOptions
      property format : String = "text"
      property dir : String?
    end

    DEFAULT_CORPUS_DIR = "corpus/crystal"

    CORPUS_USAGE = <<-TEXT
      Usage: tartan corpus [directory] [options]

      Translates every `.cr` file in the directory, proves each method through
      Lean, and compares the result with the `# expect: <verdict>` line at the
      top of the file.  Verdicts are proven, unproven, cutoff and error.

      Options:
        --format FORMAT   text or json (default: text)
        -h, --help        Show this help

      Exit codes: 0 every file matches, 1 a file does not match, 2 execution
      limit.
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
        --format FORMAT  text or json (default: text)
        -h, --help   Show this help

      Use `-` as the input path to read the payload from stdin.

      Exit codes: 0 proven or conditional, 1 refuted or a bundle that does not
      check out, 2 execution limit, 3 a valid bundle whose recorded Lean core or
      contract table differs from the files on disk.
      TEXT

    # Parsed options for the `cert` command.
    class CertOptions
      property input : String?
      property output : String?
      property format : String = "text"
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
        --format FORMAT     text or json (default: text)
        -h, --help          Show this help

      Exit codes: 0 success, 2 execution limit.
      TEXT

    # Parsed options for the `cache` command.
    class CacheOptions
      property older_than : Time::Span?
      property max_bytes : Int64?
      property format : String = "text"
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
        --format FORMAT     text, json or sarif (default: text)
        --timeout SECONDS   Give up after this long (default: 60)
        -h, --help          Show this help

      Only constant premises are checked: a constant exists once the file is
      loaded, while a call premise would need a receiver and arguments.

      Exit codes: 0 every checked premise held, 1 a premise was violated,
      2 execution limit.
      TEXT

    # Parsed options for the `premise-digests` command.
    class PremiseDigestsOptions
      property format : String = "text"
      property inputs = [] of String
    end

    PREMISE_DIGESTS_USAGE = <<-TEXT
      Usage: tartan premise-digests PATH... [options]

      Print the active Ruby method definitions found in PATH and a digest of
      each definition's Prism tree.  Locations, comments, whitespace and node
      ids do not contribute to the digest, so only a body change invalidates a
      premise bound to it.  When a method is defined more than once, the last
      definition in load order is active.

      Options:
        --format FORMAT  text or json (default: text)
        -h, --help       Show this help

      Exit codes: 0 every file parsed, 2 parse or option error.
      TEXT

    # Parsed options for the `lean` command.
    class LeanOptions
      property input : String?
      property output : String?
      property format : String = "text"
      property? check = false
    end

    SERVER_USAGE = <<-TEXT
      Usage: tartan server [options]

      Serve `tartan verify` over JSON-RPC 2.0 on a unix socket, one request
      or a batch array per line of JSON, so another process checks files
      without spawning the binary per file.  The protocol lives in SERVER.md.

      Options:
        --socket PATH    Listen on PATH (default: $TARTAN_SOCKET, else
                         $XDG_CACHE_HOME/tartan/tartan.sock)
        --workspace DIR  Lean project root for every check (default: the
                         same project detection as `tartan verify`)
        --format FORMAT  json, the protocol format (default: json)
        -h, --help       Show this help

      The socket is removed on exit.

      Exit codes: 0 clean shutdown, 2 execution limit.
      TEXT

    C_AUDIT_USAGE = <<-TEXT
      Usage: tartan c-audit [options] PATH...

      Audit CRuby C sources for array and string payload accesses that lack a
      preceding RB_TYPE_P or Check_Type guard.  Clang's JSON AST is the input;
      a missing guard names the file, line and function to fix.

      Options:
        --include DIR      Add an include directory for Clang (repeatable)
        --declarations PATH
                           Link C functions to RBS-derived declarations
        --compile-commands PATH
                           Read -I flags from a compile_commands.json
        --format FORMAT    text or json (default: text)
        -h, --help       Show this help

      Exit codes: 0 every access was guarded, 1 a missing guard was found,
      2 a clang or option error.
      TEXT

    LAW_USAGE = <<-TEXT
      Usage: tartan law [options] FILE...

      Check every law in the given .law files with `lake env lean`. A law is
      proven when Lean accepts the generated theorem, refuted only when Lean
      accepts the negated ensures clause at one concrete type assignment found
      by sampling, and a cutoff otherwise.

      Options:
        --format FORMAT    text or json (default: text)
        -h, --help         Show this help

      Exit codes: 0 every law was proven, 1 a law was refuted, 2 a cutoff,
      parse, Lean or option error.
      TEXT

    C_VERIFY_USAGE = <<-TEXT
      Usage: tartan c-verify [options] PATH...

      Emit a Lean obligation for every length clamp and every RARRAY_AREF
      element access recognised in CRuby C sources and check it against the
      `Tartan.CRuby` model with `lake env lean`. A clamp is
      `if (cond) { len = orig - pos; }` with no else branch; the obligation is
      that the stored `len` is at most `orig - pos`. An element access guarded
      by a rejecting check (`i < 0 || len <= i` then return or raise) has
      `0 <= i < len` proved; an unguarded one is refuted with a witness index.
      A failed proof is called refuted only when Lean accepts a concrete
      counterexample.

      Options:
        --include DIR      Add an include directory for Clang (repeatable)
        --include-dir DIR  Pin a Ruby header directory instead of asking ruby on PATH (repeatable)
        --compile-commands PATH
                           Read -I flags from a compile_commands.json
        --platform WIDTH   rb_len_t width: lp64/llp64 (Int64) or ilp32 (Int32); inferred from Clang otherwise
        --format FORMAT    text or json (default: text)
        -h, --help       Show this help

      Without --include, a compile_commands.json beside the file (or above it)
      supplies include paths, and otherwise the Ruby headers of the Ruby on
      PATH are used. --include-dir or TARTAN_RUBY_HEADERS pins the header
      directories instead of asking the Ruby on PATH. Proven and refuted
      verdicts are cached under the proof cache directory keyed by the
      obligation, toolchain, core, emitter, headers and Ruby version; a cached
      result prints (cached) and does not run Lean.

      Exit codes: 0 every obligation was proven, 1 a clamp was refuted, 2 a
      clang, Lean or option error, 3 an obligation stayed a cutoff.
      TEXT

    ZJIT_AUDIT_USAGE = <<-TEXT
      Usage: tartan zjit-audit [options] PATH...

      Audit ZJIT HIR dumps produced by `ruby --zjit --zjit-dump-hir` against
      the transfer rules of a narrow ZJIT instruction subset. A mismatch is a
      candidate for triage with its source location and repro command.

      Options:
        --format FORMAT    text or json (default: text)
        -h, --help       Show this help

      Exit codes: 0 no candidates, 1 a candidate was found, 2 a parse or option
      error.
      TEXT

    YARV_AUDIT_USAGE = <<-TEXT
      Usage: tartan yarv-audit [options] PATH.rb

      Translate YARV bytecode into IR and check each call site against a
      declarations document.  A call whose calldata contradicts a declaration,
      or whose ARGS_SIMPLE fast path would be unsound, is reported with its
      source location and a repro command.

      Options:
        --format FORMAT        text or json (default: text)
        --declarations PATH    RBS-derived declarations document
        --dump PATH            audit a saved yarv_dump.rb JSON instead of
                               compiling PATH.rb
        -h, --help             Show this help

      Exit codes: 0 no refuted call and no candidate, 1 a refuted call or a
      candidate was found, 2 a parse, option or toolchain error.
      TEXT

    YJIT_AUDIT_USAGE = <<-TEXT
      Usage: tartan yjit-audit [options] LOG...

      Replay YJIT compile logs produced by `ruby --yjit --yjit-log=FILE`
      against the block-version model. A second compile of the same block
      without a modelled invalidation, or a side-exit sample with no modelled
      guard, is a candidate for triage.

      Options:
        --format FORMAT    text or json (default: text)
        -h, --help       Show this help

      Exit codes: 0 no candidates, 1 a candidate was found, 2 a parse or option
      error.
      TEXT

    DECLARATIONS_USAGE = <<-TEXT
      Usage: tartan declarations [options] PATH...

      Convert RBS (.rbs) and Sorbet RBI (.rbi) signatures into the
      schema_version 1 declarations document that `tartan verify --declarations`
      reads.  Directories are walked recursively.

      Options:
        -o, --output PATH        Write the document to PATH (default: stdout)
        --manifest PATH          Write the provenance sidecar to PATH
        --gem NAME               Mark the document as a gem's external signatures
        --gem-version VERSION    Gem version paired with --gem
        -h, --help               Show this help

      Unsupported constructs are printed as `file:line: message` on stderr and
      omitted rather than widened to untyped, so the rest of the document stays
      usable.  The manifest records each input file with its raw SHA-256, the
      converter version, and the canonical digest of the produced document.

      Exit codes: 0 every signature was converted, 1 an unsupported construct
      was found, 2 execution or option error.
      TEXT

    CALLERS_USAGE = <<-TEXT
      Usage: tartan callers --declarations PATH [options] PATH...

      Check every call site in the given Ruby and Crystal files, or directories
      walked recursively, against an imported declarations document.  The
      receiver and argument types come from the frontend's inferred IR.

      Options:
        --declarations PATH   Read declared signatures from PATH, `-` for stdin
        --format FORMAT       text or json (default: text)
        -h, --help            Show this help

      A call is proven when every argument type is a subtype of the declared
      parameter type, refuted when an argument is visibly outside it, and a
      cutoff when the receiver is ambiguous or the declaration is missing.

      Exit codes: 0 no refuted call site, 1 a call site was refuted, 2 execution
      or option error.
      TEXT

    RUNTIME_USAGE = <<-TEXT
      Usage: tartan runtime [options] [--] COMMAND [ARGS...]

      Run COMMAND (usually a Ruby test command) with a TracePoint collector,
      compare observed argument and return classes with declared or inferred
      types, and report the result.  Ruby classes are normalized to Tartan
      types; Array and Hash elements are sampled to a bounded depth.

      Options:
        --paths PATH            Watch source paths (repeatable; default: .)
        --declarations PATH     Declarations document with parameter/return types
        --format FORMAT         text or json (default: text)
        --enforce               Check calls against declarations in the child
        --fail-fast             With --enforce, raise on the first violation
        --baseline PATH         Compare observed coverage and violations to PATH
        --write-baseline PATH   Write the observed baseline to PATH
        --samples N             Sample at most N elements per Array/Hash (default: 5)
        --depth N               Sample nested containers to depth N (default: 2)
        --c-calls               Count C method calls attributed to the observed paths
        --self-test             Prove a wrong declaration reports violated
        -h, --help              Show this help

      Exit codes: 0 every observed class matches, 1 a violation was found,
      2 an option or execution error, 4 the observed-method baseline was not met.
      TEXT

    DOCTOR_USAGE = <<-TEXT
      Usage: tartan doctor [options]

      Check that the runtime toolchain (Lean, lake, elan) is complete. In a
      TARTAN source checkout the C compiler, clang and the pinned prism cache
      are required too; a released binary reports them as optional.

      Options:
        --format FORMAT  text or json (default: text)
        -h, --help       Show this help

      Exit codes: 0 every required tool was found, 2 a required tool is missing
      or an option is invalid.
      TEXT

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

    # Coverage and report are two shapes of the same run, so they share one
    # dispatch arm instead of two branches that only differ in the printer.
    private def self.reporting_command(command : String, args : Array(String), output : IO, error : IO, input : IO) : Int32
      command == "coverage" ? coverage(args, output, error, input) : report_command(args, output, error, input)
    end

    private def self.proof_command(command : String, args : Array(String), output : IO, error : IO, input : IO) : Int32
      case command
      when "c-verify"        then c_verify(args, output, error)
      when "signature-audit" then signature_audit(args, output, error, input)
      else                        law(args, output, error)
      end
    end

    private def self.audit_command(command : String, args : Array(String), output : IO, error : IO) : Int32
      case command
      when "c-audit"    then c_audit(args, output, error)
      when "zjit-audit" then zjit_audit(args, output, error)
      else                   yjit_audit(args, output, error)
      end
    end

    private def self.dispatch(argv : Array(String), output : IO, error : IO, input : IO) : Int32
      case argv.first
      when "c-audit", "zjit-audit", "yjit-audit", "yarv-audit"
        audit_command(argv.first, argv[1..], output, error, input)
      when "declarations", "callers"
        tool_command(argv.first, argv[1..], output, error, input)
      when "c-verify", "signature-audit", "law"
        proof_command(argv.first, argv[1..], output, error, input)
      when "doctor" then doctor(argv[1..], output, error)
      when "lean"   then lean(argv[1..], output, error, input)
      when "verify" then verify(argv[1..], output, error, input)
      when "ir"     then ir(argv[1..], output, error, input)
      when "coverage", "report"
        reporting_command(argv.first, argv[1..], output, error, input)
      when "corpus", "cert", "premises", "premise-digests", "runtime"
        offline_command(argv.first, argv[1..], output, error, input)
      when "server" then server(argv[1..], output, error)
      when "cache"  then cache(argv[1..], output, error)
      else               unknown_command(argv.first, error)
      end
    end

    private def self.audit_command(
      command : String,
      args : Array(String),
      output : IO,
      error : IO,
      input : IO,
    ) : Int32
      case command
      when "c-audit"    then c_audit(args, output, error)
      when "zjit-audit" then zjit_audit(args, output, error)
      when "yjit-audit" then yjit_audit(args, output, error)
      else                   yarv_audit(args, output, error, input)
      end
    end

    private def self.tool_command(
      command : String,
      args : Array(String),
      output : IO,
      error : IO,
      input : IO,
    ) : Int32
      command == "declarations" ? declarations(args, output, error) : callers(args, output, error, input)
    end

    private def self.offline_command(
      command : String,
      args : Array(String),
      output : IO,
      error : IO,
      input : IO,
    ) : Int32
      case command
      when "corpus"          then corpus(args, output, error)
      when "cert"            then cert(args, output, error, input)
      when "premise-digests" then premise_digests(args, output, error)
      when "runtime"         then runtime_command(args, output, error, input)
      else                        premises(args, output, error)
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
      return unless arg == "--output" || arg == "-o" || arg == "--declarations" || arg == "--format"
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
      when "--output", "-o", "--declarations", "--format"
        return ir_error(error, "#{arg} requires a value") unless value
        ir_value_option(arg, value, options)
      else
        return parse_ir_positional(arg, options, error)
      end
      nil
    end

    private def self.ir_value_option(arg : String, value : String, options : IrOptions) : Nil
      case arg
      when "--output", "-o" then options.output = value
      when "--declarations" then options.declarations = value
      else                       options.format = value
      end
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
      format = options.format
      return ir_error(error, "unknown format #{format}") unless {"json", "text", "sarif"}.includes?(format)
      result = translate_file(input, declarations(options.declarations, input_io))
      report_warnings(result.warnings, error)
      cutoffs = result.cutoffs + result.file_cutoffs
      code = cutoffs.empty? ? EXIT_OK : EXIT_ERROR
      report_unused_declarations(result.missing_declarations, result.declined_declarations, input, error)
      report_cutoffs(cutoffs, error) unless format == "sarif"
      payload = case format
                when "json" then ir_json(result)
                when "text" then ir_text(result)
                else             SARIF.from_cutoffs(cutoffs, {"file" => input, "exit_code" => code.to_s})
                end
      write_output(payload, options.output, output)
      code
    rescue ex
      ir_error(error, frontend_failure(ex))
    end

    private def self.ir_json(result : Frontends::Syntax::Result) : String
      String.build do |io|
        io << '['
        result.methods.each_with_index do |method, index|
          io << ',' if index > 0
          io << method.canonical_json
        end
        io << ']'
      end
    end

    private def self.ir_text(result : Frontends::Syntax::Result) : String
      String.build do |io|
        result.methods.each do |method|
          io << method.symbol << ": " << method.return_type.to_lean << '\n'
        end
      end
    end

    private def self.write_output(payload : String, path : String?, output : IO) : Nil
      if path
        File.write(path, payload.ends_with?('\n') ? payload : payload + "\n")
      else
        output.puts payload
      end
    end

    private def self.translate_file(
      path : String,
      declarations : Contracts::Declarations::Set? = nil,
      globals : Hash(String, IR::Type)? = nil,
    ) : Frontends::Syntax::Result
      Frontends.translate_file(path, declarations, globals)
    end

    # Declared signatures are optional: without them a language with no
    # annotations has nothing to prove against and every goal is inferred from
    # the body.
    private def self.declarations(
      path : String?,
      input : IO = STDIN,
      trust_gem_rbs : Bool = false,
    ) : Contracts::Declarations::Set?
      return unless path
      # `-` reads the document from stdin, so a producer can pipe it in.
      set = path == "-" ? Contracts::Declarations.from_json(input.gets_to_end) : Contracts::Declarations.load(path)
      Contracts::GemRbs.apply(set, trust_gem_rbs)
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

    # A declarations document may cover several files.  Warn only about the
    # signatures that name this file's own types, not about the rest of the
    # project document.  It never changes the verdict or the exit code.
    private def self.report_unused_declarations(
      missing : Array(Contracts::Declarations::Signature),
      declined : Array(Contracts::Declarations::Signature),
      file : String,
      error : IO,
    ) : Nil
      missing.each do |signature|
        error.puts "tartan: warning: [tartan.declaration_missing] declaration for #{signature.symbol} has no method in #{file}"
      end
      declined.each do |signature|
        error.puts "tartan: warning: declaration for #{signature.symbol} was not used"
      end
    end

    private def self.report_warnings(warnings : Array(String), error : IO) : Nil
      warnings.each { |warning| error.puts "tartan: warning: #{warning}" }
    end

    private def self.report_cutoffs(
      cutoffs : Array(IR::CutoffEvent),
      error : IO,
      label : String = "tartan ir",
    ) : Nil
      cutoffs.each do |cutoff|
        error.puts "#{label}: #{cutoff.reason.to_token}: #{cutoff.symbol}: #{cutoff.message}"
        error.puts "  hint: #{cutoff.reason.hint}"
      end
    end

    private def self.corpus(args : Array(String), output : IO, error : IO) : Int32
      return corpus_usage(output) if args.includes?("--help") || args.includes?("-h")
      options = CorpusOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        if arg == "--format"
          index += 1
          return corpus_error(error, "--format requires a value") if index >= args.size
          options.format = args[index]
        elsif arg.starts_with?('-')
          return corpus_error(error, "unknown option #{arg}")
        elsif options.dir
          return corpus_error(error, "expected at most one directory")
        else
          options.dir = arg
        end
        index += 1
      end
      run_corpus(options, output, error)
    end

    private def self.corpus_usage(output : IO) : Int32
      output.print CORPUS_USAGE
      EXIT_OK
    end

    private def self.run_corpus(options : CorpusOptions, output : IO, error : IO) : Int32
      return corpus_error(error, "unknown format #{options.format}") unless {"text", "json"}.includes?(options.format)
      directory = options.dir || DEFAULT_CORPUS_DIR
      outcomes = Corpus.run(directory)
      return corpus_error(error, "no corpus files in #{directory}") if outcomes.empty?
      failed = outcomes.count { |outcome| !outcome.ok? }
      if options.format == "json"
        output.puts corpus_json(outcomes, failed)
      else
        outcomes.each { |outcome| output.puts outcome }
        output.puts "#{outcomes.size - failed}/#{outcomes.size} corpus files match"
      end
      failed.zero? ? EXIT_OK : EXIT_REFUTED
    end

    private def self.corpus_json(outcomes : Array(Corpus::Outcome), failed : Int32) : String
      JSON.build do |json|
        json.object do
          json.field "version", 1
          json.field "total", outcomes.size
          json.field "matched", outcomes.size - failed
          json.field "files" do
            json.array do
              outcomes.each do |outcome|
                json.object do
                  json.field "name", outcome.name
                  json.field "expected", outcome.expected
                  json.field "observed", outcome.observed
                  json.field "ok", outcome.ok?
                  json.field "detail", outcome.detail
                end
              end
            end
          end
        end
      end
    end

    private def self.cert(args : Array(String), output : IO, error : IO, input_io : IO) : Int32
      options = CertOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        value = (arg == "--cert-dir" || arg == "--format") ? args[index + 1]? : nil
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
      when "--cert-dir", "--format"
        return cert_error(error, "#{arg} requires a value") unless value
        arg == "--cert-dir" ? options.output = value : options.format = value
      else
        return cert_positional(arg, options, error)
      end
      nil
    end

    private def self.cert_positional(arg : String, options : CertOptions, error : IO) : Int32?
      return cert_error(error, "unknown option #{arg}") if arg.starts_with?('-') && arg != "-"
      return cert_error(error, "expected one input path") if options.input
      options.input = arg
      nil
    end

    private def self.run_cert(options : CertOptions, output : IO, error : IO, input_io : IO) : Int32
      input = options.input
      return cert_error(error, "missing input path") unless input
      return cert_error(error, "unknown format #{options.format}") unless {"text", "json"}.includes?(options.format)
      return check_cert(input, output, error, options.format) if options.check?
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
      report, bundle = Certificate.certify(method, lake, ".", Diagnostics::Verifier.project_dir, lean, refute)
      # Nothing proved means nothing to certify: a bundle whose theorem says
      # `top <: top` is evidence of nothing at all.
      if report.verdict.cutoff?
        print_cert_cutoff(report, options.format, output)
        return report.exit_code
      end
      dir = Certificate::Store.write(bundle, options.output || Certificate::Store.default_root)
      if options.format == "json"
        output.puts bundle.manifest.to_json
      else
        print_certificate(report, bundle, dir, output)
      end
      report.exit_code
    end

    private def self.print_cert_cutoff(report : Diagnostics::Report, format : String, output : IO) : Nil
      if format == "json"
        output.puts report.to_json
        return
      end
      output.puts "verdict     #{report.verdict.to_token}"
      report.diagnostics.each { |diagnostic| output.puts "diagnostic  #{diagnostic.code}: #{diagnostic.message}" }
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

    private def self.check_cert(input : String, output : IO, error : IO, format : String = "text") : Int32
      dir = File.directory?(input) ? input : File.join(Certificate::Store.default_root, input)
      return cert_error(error, "no bundle at #{dir}") unless File.directory?(dir)
      checker = Certificate::Checker.new(dir, Process.find_executable("lake"))
      if checker.check
        return cert_ok(dir, output, format)
      end
      if format == "json"
        output.puts cert_check_json(dir, checker.problems, checker.stale)
      else
        checker.problems.each { |problem| error.puts "tartan cert: #{problem}" }
        checker.stale.each { |problem| error.puts "tartan cert: stale: #{problem}" }
      end
      checker.problems.empty? && !checker.stale.empty? ? EXIT_STALE : EXIT_REFUTED
    end

    private def self.cert_ok(dir : String, output : IO, format : String = "text") : Int32
      if format == "json"
        output.puts cert_check_json(dir, [] of String, [] of String)
      else
        output.puts "certificate #{File.basename(dir)} checks out"
      end
      EXIT_OK
    end

    private def self.cert_check_json(dir : String, problems : Array(String), stale : Array(String)) : String
      JSON.build do |json|
        json.object do
          json.field "version", 1
          json.field "cert_id", File.basename(dir)
          json.field "ok", problems.empty? && stale.empty?
          json.field "problems" do
            json.array { problems.each { |problem| json.string(problem) } }
          end
          json.field "stale" do
            json.array { stale.each { |problem| json.string(problem) } }
          end
        end
      end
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

    private def self.premise_digests(args : Array(String), output : IO, error : IO) : Int32
      options = PremiseDigestsOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        case arg
        when "--help", "-h"
          output.print PREMISE_DIGESTS_USAGE
          return EXIT_OK
        when "--format"
          index += 1
          return premise_digests_error(error, "--format requires a value") if index >= args.size
          options.format = args[index]
        else
          return premise_digests_error(error, "unknown option #{arg}") if arg.starts_with?('-')
          options.inputs << arg
        end
        index += 1
      end
      run_premise_digests(options, output, error)
    end

    private def self.run_premise_digests(options : PremiseDigestsOptions, output : IO, error : IO) : Int32
      return premise_digests_error(error, "missing input path") if options.inputs.empty?
      format = options.format
      return premise_digests_error(error, "unknown format #{format}") unless {"text", "json"}.includes?(format)

      files = premise_digest_files(options.inputs)
      return premise_digests_error(error, "no Ruby files found") if files.empty?

      definitions = premise_digest_definitions(files, error)
      return EXIT_ERROR unless definitions
      print_premise_digests(definitions, format, output)
      EXIT_OK
    rescue ex
      premise_digests_error(error, frontend_failure(ex))
    end

    private def self.premise_digest_definitions(files : Array(String), error : IO) : Array(PremiseDigest::Definition)?
      sources = files.map { |file| {file, File.read(file)} }
      sources.each do |file, source|
        message = PremiseDigest.parse_error(source)
        next unless message

        premise_digests_error(error, "#{file}: #{message}")
        return
      end
      PremiseDigest.active_for_sources(sources)
    end

    private def self.print_premise_digests(definitions : Array(PremiseDigest::Definition), format : String, output : IO) : Nil
      if format == "json"
        output.puts premise_digests_json(definitions)
      else
        definitions.each do |definition|
          output.puts "#{definition.symbol}\t#{definition.file}:#{definition.line}\t#{definition.digest}"
        end
      end
    end

    private def self.premise_digest_files(inputs : Array(String)) : Array(String)
      files = [] of String
      inputs.each do |input|
        if Dir.exists?(input)
          Dir.glob(File.join(input, "**", "*.rb")).sort.each { |file| files << file }
        elsif File.file?(input)
          files << input
        else
          raise "no such file or directory: #{input}"
        end
      end
      files.uniq
    end

    private def self.premise_digests_json(definitions : Array(PremiseDigest::Definition)) : String
      JSON.build do |json|
        json.object do
          json.field "version", 1
          json.field "definitions" do
            json.array { definitions.each(&.to_json(json)) }
          end
        end
      end
    end

    private def self.premise_digests_error(error : IO, message : String) : Int32
      error.puts "tartan premise-digests: #{message}"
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
      return premises_error(error, "unknown format #{format}") unless {"text", "json", "sarif"}.includes?(format)
      result = translate_file(input)
      report_warnings(result.warnings, error)
      cutoffs = result.cutoffs + result.file_cutoffs
      report_cutoffs(cutoffs, error, "tartan premises") unless format == "sarif"
      return print_empty_premises(input, format, cutoffs, output) if result.premises.empty?
      ruby = options.ruby || Process.find_executable("ruby")
      return premises_error(error, "ruby not found on PATH") unless ruby
      report = check_premises(input, result.premises, ruby, options.timeout, error)
      return EXIT_ERROR unless report
      print_premises(input, format, report, cutoffs, output)
      report.violated.empty? ? EXIT_OK : EXIT_REFUTED
    rescue ex
      premises_error(error, frontend_failure(ex))
    end

    private def self.check_premises(
      input : String,
      premises : Array(Premises::Premise),
      ruby : String,
      timeout : Float64?,
      error : IO,
    ) : Premises::Runner::Report?
      span = timeout ? timeout.seconds : Premises::Runner::DEFAULT_TIMEOUT
      report = Premises::Runner.check(input, premises, ruby, span)
      return report if report.status.zero?
      premises_option_error(error, premises_failure(report))
    end

    private def self.premises_option_error(error : IO, message : String) : Nil
      premises_error(error, message)
      nil
    end

    # An empty answer is still an answer: a consumer reading the JSON stream
    # must not have to parse prose to learn there was nothing to check.
    private def self.print_empty_premises(
      input : String,
      format : String,
      cutoffs : Array(IR::CutoffEvent),
      output : IO,
    ) : Int32
      case format
      when "json"  then output.puts premises_json_empty(input)
      when "sarif" then output.puts SARIF.log(cutoffs: cutoffs, properties: {"file" => input})
      else              output.puts "tartan premises: no open premises in #{input}"
      end
      EXIT_OK
    end

    private def self.print_premises(
      input : String,
      format : String,
      report : Premises::Runner::Report,
      cutoffs : Array(IR::CutoffEvent),
      output : IO,
    ) : Nil
      case format
      when "json"  then output.puts premises_json(input, report)
      when "sarif" then output.puts SARIF.from_premises(input, report, cutoffs)
      else              output.puts premises_text(report)
      end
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
          if value = check.runtime_reads
            io << " value=#{value}"
          end
          if provenance = check.provenance
            io << " [#{provenance.file}:#{provenance.line} digest=#{provenance.digest}]"
          end
          io << '\n'
        end
        counts = report.checks.map(&.outcome.to_token).tally
        io << report.checks.size << " premises: "
        io << counts.map { |token, count| "#{count} #{token}" }.join(", ")
      end
    end

    private def self.premises_json_empty(input : String) : String
      %({"version":1,"file":#{input.inspect},"violated":0,"premises":[]})
    end

    private def self.premises_json(input : String, report : Premises::Runner::Report) : String
      JSON.build do |json|
        json.object do
          json.field "version", 1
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
      nil
    end

    private def self.run_coverage(options : CoverageOptions, output : IO, error : IO, input_io : IO) : Int32
      return coverage_error(error, "missing input path") if options.inputs.empty?
      format = options.format
      return coverage_error(error, "unknown format #{format}") unless {"text", "json", "sarif"}.includes?(format)

      lake = Process.find_executable("lake")
      return coverage_error(error, "lake not found on PATH") unless lake

      files = expansion(options.inputs)
      return coverage_error(error, "no .cr files found") if files.empty?

      report = coverage_report(files, lake, Coverage::Timeouts.of(options.timeout), declarations(options.declarations, input_io))

      if path = options.write_baseline_path
        write_baseline(path, report, output)
        return EXIT_OK
      end

      case format
      when "json"  then output.puts report.to_json
      when "sarif" then output.puts SARIF.from_coverage(report)
      else              output.puts report.to_text(options.inputs.join(" "))
      end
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
      globals = Hash(String, IR::Type).new
      files.each do |file|
        label = coverage_label(file)
        collect_file(file, label, declarations, timeouts, verifier, entries, events, file_events, globals)
      end
      Coverage::Report.new(entries, events, file_events)
    end

    # A file the frontend cannot even parse still lands in the report as one
    # cutoff entry: aborting the run would discard the verdicts of every other
    # file, which is a much bigger loss than one unreadable file.
    private def self.collect_file(
      file : String,
      label : String,
      declarations : Contracts::Declarations::Set?,
      timeouts : Coverage::Timeouts,
      verifier : Coverage::BatchVerifier,
      entries : Array(Coverage::Entry),
      events : Array(IR::CutoffEvent),
      file_events : Array(IR::CutoffEvent),
      globals : Hash(String, IR::Type),
    ) : Nil
      result = translate_file(file, declarations, globals)
      entries.concat(verifier.verify(label, result.methods, result.cutoffs, timeouts))
      events.concat(result.cutoffs)
      file_events.concat(result.file_cutoffs)
    rescue ex : Frontends::Syntax::ParseError | Frontends::Syntax::InternalError
      reason = IR::CutoffReason::UnsupportedSyntax
      event = IR::CutoffEvent.new(reason, Frontends::Syntax::Frontend::FILE_SYMBOL, frontend_failure(ex))
      file_events << event
      entries << Coverage::Entry.new(label, event.symbol, "cutoff", 0, reason.to_token)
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

    private def self.report_command(args : Array(String), output : IO, error : IO, input_io : IO) : Int32
      if args.includes?("-h") || args.includes?("--help")
        output.print REPORT_USAGE
        return EXIT_OK
      end
      options = parse_report_args(args, error) || return EXIT_ERROR
      return report_error(error, "missing input path") if options.inputs.empty?
      return report_error(error, "unknown format #{options.format}") unless Report::FORMATS.includes?(options.format)
      run_report(options, output, error, input_io)
    rescue ex
      report_error(error, frontend_failure(ex))
    end

    private def self.parse_report_args(args : Array(String), error : IO) : ReportOptions?
      options = ReportOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        if REPORT_VALUE_FLAGS.includes?(arg)
          index += 1
          value = args[index]?
          return report_arg_error(error, "#{arg} requires a value") unless value
          set_report_option(options, arg, value)
        elsif arg.starts_with?('-')
          return report_arg_error(error, "unknown option #{arg}")
        else
          options.inputs << arg
        end
        index += 1
      end
      options
    end

    private def self.report_arg_error(error : IO, message : String) : Nil
      error.puts "tartan report: #{message}"
      nil
    end

    private def self.set_report_option(options : ReportOptions, arg : String, value : String) : Nil
      case arg
      when "--format"       then options.format = value
      when "--out"          then options.output_path = value
      when "--declarations" then options.declarations = value
      when "--runtime"      then options.runtime = value
      end
    end

    private def self.run_report(options : ReportOptions, output : IO, error : IO, input_io : IO) : Int32
      lake = Process.find_executable("lake")
      return report_error(error, "lake not found on PATH") unless lake
      files = expansion(options.inputs)
      return report_error(error, "no .cr or .rb files found") if files.empty?
      observed = report_observed(options.runtime, error)
      return EXIT_ERROR if options.runtime && observed.nil?
      document = report_document(files, lake, options, observed, input_io, error)
      write_report(document, options, output)
      document.exit_code
    end

    private def self.report_observed(path : String?, error : IO) : Set(String)?
      return unless path
      load_observed_symbols(path, error)
    end

    # One unreadable file becomes one file-level cutoff: dropping the verdicts of
    # every other file is a much bigger loss than that.
    private def self.report_document(
      files : Array(String),
      lake : String,
      options : ReportOptions,
      observed : Set(String)?,
      input_io : IO,
      error : IO,
    ) : Report::Document
      declarations = declarations(options.declarations, input_io)
      outcomes = [] of Verify::Outcome
      failures = [] of Tuple(String, String)
      files.each do |file|
        outcome = Verify.file(file, declarations, lake: lake, observed: observed)
        report_unused_declarations(outcome.missing_declarations, outcome.declined_declarations, file, error)
        report_warnings(outcome.warnings, error)
        outcomes << outcome
      rescue ex : Frontends::Syntax::ParseError | Frontends::Syntax::InternalError
        failures << {file, frontend_failure(ex)}
      end
      Report.build(outcomes, failures: failures)
    end

    private def self.write_report(document : Report::Document, options : ReportOptions, output : IO) : Nil
      text = case options.format
             when "json"  then document.to_json
             when "sarif" then document.to_sarif
             else              document.to_markdown
             end
      if path = options.output_path
        File.write(path, text)
      else
        output.print text
      end
    end

    private def self.report_error(error : IO, message : String) : Int32
      error.puts "tartan report: #{message}"
      EXIT_ERROR
    end

    # Parsed options for the `report` command.
    class ReportOptions
      property inputs = [] of String
      property format : String = "markdown"
      property output_path : String?
      property declarations : String?
      property runtime : String?
    end

    REPORT_VALUE_FLAGS = {"--format", "--out", "--declarations", "--runtime"}

    REPORT_USAGE = <<-TEXT
      Usage: tartan report <path>... [options]

      Verify every method under the given files or directories and write one
      audit report: the summary counts, proven obligations, refuted obligations
      with their witness, cutoffs with a reason and span, and which methods a
      runtime report observed.

      Options:
        --format FORMAT      markdown, json or sarif (default: markdown)
        --out PATH           Write the report to PATH instead of stdout
        --declarations PATH  Read declared signatures from PATH, `-` for stdin
        --runtime PATH       Mark methods observed from a `tartan runtime --format json` report
        -h, --help           Show this help

      Paths are written relative to the working directory and the document
      carries no timestamp, so two runs over one tree are byte identical.

      Exit codes: 0 every method proven or conditional, 1 a method was refuted,
      2 an execution error or a method was cut off.
      TEXT

    private def self.signature_audit(args : Array(String), output : IO, error : IO, input : IO) : Int32
      if args.includes?("-h") || args.includes?("--help")
        output.print SIGNATURE_AUDIT_USAGE
        return EXIT_OK
      end
      options = parse_signature_audit_args(args, error) || return EXIT_ERROR
      return signature_audit_error(error, "missing input path") if options.inputs.empty?
      return signature_audit_error(error, "unknown format #{options.format}") unless SignatureAudit::FORMATS.includes?(options.format)
      unless options.declarations || options.gem
        return signature_audit_error(error, "--declarations PATH or --gem NAME --gem-version VERSION is required")
      end
      if options.gem.nil? != options.gem_version.nil?
        return signature_audit_error(error, "--gem and --gem-version must be supplied together")
      end
      run_signature_audit(options, output, error, input)
    rescue ex
      signature_audit_error(error, frontend_failure(ex))
    end

    private def self.parse_signature_audit_args(args : Array(String), error : IO) : SignatureAuditOptions?
      options = SignatureAuditOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        if SIGNATURE_AUDIT_VALUE_FLAGS.includes?(arg)
          index += 1
          value = args[index]?
          return signature_audit_arg_error(error, "#{arg} requires a value") unless value
          set_signature_audit_option(options, arg, value)
        elsif arg.starts_with?('-')
          return signature_audit_arg_error(error, "unknown option #{arg}")
        else
          options.inputs << arg
        end
        index += 1
      end
      options
    end

    private def self.signature_audit_arg_error(error : IO, message : String) : Nil
      error.puts "tartan signature-audit: #{message}"
      nil
    end

    private def self.set_signature_audit_option(options : SignatureAuditOptions, arg : String, value : String) : Nil
      case arg
      when "--format"       then options.format = value
      when "--declarations" then options.declarations = value
      when "--gem"          then options.gem = value
      when "--gem-version"  then options.gem_version = value
      end
    end

    private def self.run_signature_audit(options : SignatureAuditOptions, output : IO, error : IO, input : IO) : Int32
      lake = Process.find_executable("lake")
      return signature_audit_error(error, "lake not found on PATH") unless lake
      workspace = Diagnostics::Verifier.project_dir
      unless File.exists?(File.join(workspace, "lakefile.lean")) || File.exists?(File.join(workspace, "lakefile.toml"))
        return signature_audit_error(error, "no Lean project in #{workspace}: expected lakefile.lean or lakefile.toml")
      end
      declarations = signature_audit_declarations(options, input)
      files = expansion(options.inputs)
      return signature_audit_error(error, "no .cr or .rb files found") if files.empty?
      report = SignatureAudit.audit(signature_audit_methods(files, declarations, error), lake, workspace)
      output.print(options.format == "json" ? report.to_json : report.to_text)
      report.exit_code
    end

    private def self.signature_audit_methods(
      files : Array(String),
      declarations : Contracts::Declarations::Set,
      error : IO,
    ) : Array(IR::Method)
      methods = [] of IR::Method
      files.each do |file|
        result = translate_file(file, declarations)
        methods.concat(result.methods)
      rescue ex
        error.puts "tartan signature-audit: warning: #{file}: #{frontend_failure(ex)}"
      end
      methods
    end

    private def self.signature_audit_declarations(options : SignatureAuditOptions, input : IO) : Contracts::Declarations::Set
      if path = options.declarations
        return signature_audit_source_declarations(path, options, input)
      end
      if gem = options.gem
        if version = options.gem_version
          return signature_audit_gem_declarations(gem, version)
        end
      end
      raise Contracts::Error.new("--gem and --gem-version must be supplied together")
    end

    private def self.signature_audit_gem_declarations(gem : String, version : String) : Contracts::Declarations::Set
      paths = signature_audit_gem_paths(gem, version)
      raise Contracts::Error.new("no RBS source for #{gem} #{version} in the cache") if paths.empty?
      converted = Contracts::Converter.convert_paths(paths, gem, version)
      Contracts::Declarations.from_json(converted.document)
    end

    # `--declarations` takes a converted JSON document, or an RBS/RBI source
    # that is converted on the spot so one command can run on a project that
    # only has a `sig/` directory.
    private def self.signature_audit_source_declarations(
      path : String,
      options : SignatureAuditOptions,
      input : IO,
    ) : Contracts::Declarations::Set
      return Contracts::Declarations.from_json(input.gets_to_end) if path == "-"
      if File.directory?(path) || path.ends_with?(".rbs") || path.ends_with?(".rbi")
        converted = Contracts::Converter.convert_paths([path], options.gem, options.gem_version)
        return Contracts::Declarations.from_json(converted.document)
      end
      Contracts::Declarations.load(path)
    end

    private def self.signature_audit_gem_paths(gem : String, version : String) : Array(String)
      base = ENV["XDG_CACHE_HOME"]? || File.join(Path.home.to_s, ".cache")
      cache = File.join(base, "tartan")
      candidates = [File.join(cache, "gems", "#{gem}-#{version}"), File.join(cache, "gemrbs", gem)]
      candidates.select { |dir| File.directory?(dir) }
    end

    private def self.signature_audit_error(error : IO, message : String) : Int32
      error.puts "tartan signature-audit: #{message}"
      EXIT_ERROR
    end

    class SignatureAuditOptions
      property inputs = [] of String
      property format : String = "text"
      property declarations : String?
      property gem : String?
      property gem_version : String?
    end

    SIGNATURE_AUDIT_VALUE_FLAGS = {"--format", "--declarations", "--gem", "--gem-version"}

    SIGNATURE_AUDIT_USAGE = <<-TEXT
      Usage: tartan signature-audit <path>... --declarations PATH [options]

      Find declared return types that contradict the method body.  The static
      pass picks candidates (a union carrying nil against a non-nil declaration,
      a different primitive, or a nominal arity mismatch), then Lean checks the
      emitted obligation.  A candidate Lean rejects is a finding with a witness;
      one Lean accepts is a cutoff, not a claim about the code.

      Options:
        --declarations PATH   Declarations JSON, an RBS/RBI file or directory,
                              or `-` for stdin
        --gem NAME            Tag converted signatures as a gem's external ones
        --gem-version VERSION Version paired with --gem; without --declarations
                              reads cached RBS for the gem
        --format FORMAT       text or json (default: text)
        -h, --help            Show this help

      Text output prints one line per finding:
        <symbol>: declared <type>, body <type>, witness <value>

      Exit codes: 0 no findings, 1 a finding was confirmed, 2 an option or
      execution error.
      TEXT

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
      return unless arg == "--format" || arg == "--max-hypotheses" || arg == "--declarations" || arg == "--runtime-report"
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
      when "--trust-gem-rbs"
        options.trust_gem_rbs = true
      when "--format", "--max-hypotheses", "--declarations", "--runtime-report"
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
      case arg
      when "--format"         then options.format = value
      when "--declarations"   then options.declarations = value
      when "--runtime-report" then options.runtime_report = value
      else
        limit = value.to_i?
        return verify_error(error, "--max-hypotheses expects a number") unless limit
        options.max_hypotheses = limit
      end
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
      return verify_error(error, "unknown format #{format}") unless {"text", "json", "sarif"}.includes?(format)
      if path = options.runtime_report
        options.observed = load_observed_symbols(path, error) || return EXIT_ERROR
      end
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
        report = Verify.refuted_report(method, ex)
        if observed = options.observed
          report = report.with_observed(observed.includes?(method.symbol))
        end
        print_report(report, options.format, output, method.symbol)
        report.exit_code
      end
    end

    private def self.load_observed_symbols(path : String, error : IO) : Set(String)?
      Runtime.observed_symbols(path)
    rescue ex : JSON::ParseException | File::Error
      verify_error(error, "cannot read runtime report #{path}: #{ex.message}")
      nil
    end

    private def self.source?(input : String) : Bool
      File.file?(input) && (input.ends_with?(".cr") || input.ends_with?(".rb"))
    end

    # Every method of a source file, reported one report per method.  The exit
    # code is the worst verdict: a refutation outranks a limit, which outranks
    # undischarged premises.
    private def self.verify_source(path : String, options : VerifyOptions, output : IO, error : IO, input_io : IO) : Int32
      outcome = Verify.file(
        path,
        declarations(options.declarations, input_io, options.trust_gem_rbs?),
        lake: Process.find_executable("lake"),
        observed: options.observed,
      )
      report_unused_declarations(outcome.missing_declarations, outcome.declined_declarations, path, error)
      report_warnings(outcome.warnings, error)
      # A source run answers to the same strict policy as an IR payload, which
      # the report's own exit code does not carry.
      code = verify_source_code(outcome, options)
      if options.format == "sarif"
        reports = outcome.entries.map { |entry| {entry.symbol, entry.report} }
        output.puts SARIF.log(reports, outcome.cutoffs, {"file" => path, "exit_code" => code.to_s})
      else
        outcome.entries.each do |entry|
          output.puts "#{entry.symbol}:" if options.format == "text"
          print_report(entry.report, options.format, output, entry.symbol)
        end
        report_cutoffs(outcome.cutoffs, error, "tartan verify")
      end
      code
    end

    private def self.verify_source_code(outcome : Verify::Outcome, options : VerifyOptions) : Int32
      worst = outcome.entries.max_of? { |entry| strict_exit(entry.report, options) || entry.report.exit_code }
      worst || (outcome.cutoffs.empty? ? EXIT_OK : EXIT_ERROR)
    end

    # A false obligation needs no toolchain: two different primitive types are
    # disjoint in `Tartan.Subtype`, so no proof exists and Lean would reject the
    # module anyway.
    private def self.emit_refuted(method : IR::Method, ex : Exception, format : String, output : IO) : Int32
      report = Verify.refuted_report(method, ex)
      print_report(report, format, output, method.symbol)
      report.exit_code
    end

    private def self.verify_failure(ex : Exception, format : String, output : IO) : Int32
      report = Verify.failure_report(ex)
      print_report(report, format, output)
      report.exit_code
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
      report = Diagnostics::Verifier.verify(method, lake, Diagnostics::Verifier.project_dir, lean)
      if observed = options.observed
        report = report.with_observed(observed.includes?(method.symbol))
      end
      print_report(report, options.format, output, method.symbol)
      strict_exit(report, options) || report.exit_code
    end

    # A conditional verdict is fine by default and a failure under a strict
    # flag, so the policy lives here rather than inside the report.
    private def self.strict_exit(report : Diagnostics::Report, options : VerifyOptions) : Int32?
      open = report.hypotheses.size
      return unless options.strict? || (limit = options.max_hypotheses)
      return EXIT_UNPROVEN_ASSUMPTIONS if options.strict? && !report.assumptions.empty? && open.zero?
      return if open.zero?
      return if limit && open <= limit
      EXIT_UNPROVEN_ASSUMPTIONS
    end

    private def self.emit_report(code : String, message : String, format : String, output : IO) : Int32
      report = Diagnostics::Report.new([Diagnostics::Diagnostic.new(code, "error", message)])
      print_report(report, format, output)
      report.exit_code
    end

    private def self.print_report(
      report : Diagnostics::Report,
      format : String,
      output : IO,
      symbol : String? = nil,
    ) : Nil
      case format
      when "json"
        output.puts report.to_json
      when "sarif"
        properties = {"verdict" => report.verdict.to_token, "exit_code" => report.exit_code.to_s}
        output.puts SARIF.log([{symbol, report}], properties: properties)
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
      code, options = parse_lean_args(args, output, error)
      return code if code
      run_lean(options, output, error, input_io)
    end

    private def self.parse_lean_args(args : Array(String), output : IO, error : IO) : Tuple(Int32?, LeanOptions)
      options = LeanOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        return {lean_usage(output), options} if arg == "--help" || arg == "-h"
        step = lean_option(arg, args[index + 1]?, options, error)
        return {step, options} if step
        index += (arg == "--output" || arg == "-o" || arg == "--format") ? 2 : 1
      end
      {nil, options}
    end

    private def self.lean_usage(output : IO) : Int32
      output.print LEAN_USAGE
      EXIT_OK
    end

    private def self.lean_option(arg : String, value : String?, options : LeanOptions, error : IO) : Int32?
      case arg
      when "--check"
        options.check = true
      when "--output", "-o", "--format"
        return lean_error(error, "#{arg} requires a value") unless value
        arg == "--format" ? options.format = value : options.output = value
      else
        return parse_lean_positional(arg, options, error)
      end
      nil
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
      format = options.format
      return lean_error(error, "unknown format #{format}") unless {"text", "json"}.includes?(format)
      payload = read_payload(input, input_io)
      method = IR::Serializer.load_method(payload)
      lean = Backends::Lean4::Emitter.new.emit(method)
      rendered = format == "json" ? lean_json(method, lean) : lean
      if path = options.output
        File.write(path, rendered)
      else
        output.print rendered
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

    private def self.lean_json(method : IR::Method, lean : String) : String
      JSON.build do |json|
        json.object do
          json.field "version", 1
          json.field "symbol", method.symbol
          json.field "module", lean
        end
      end
    end

    private def self.run_lean_check(lake : String, path : String, output : IO, error : IO) : Int32
      absolute = File.expand_path(path)
      result = Process.run(lake, ["env", "lean", absolute], output: output, error: error, chdir: Diagnostics::Verifier.project_dir)
      result.success? ? EXIT_OK : EXIT_REFUTED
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

    private def self.server(args : Array(String), output : IO, error : IO) : Int32
      if args.includes?("--help") || args.includes?("-h")
        output.print SERVER_USAGE
        return EXIT_OK
      end
      options = parse_server_args(args, error)
      return EXIT_ERROR unless options
      daemon = Server::Daemon.new(options[:path], options[:workspace])
      begin
        daemon.bind
      rescue ex : Server::Error | Socket::BindError | File::Error | IO::Error
        server_error(error, "cannot listen on #{options[:path]}: #{ex.message}")
        return EXIT_ERROR
      end
      at_exit { daemon.close }
      Process.on_terminate { daemon.stop }
      output.puts "tartan server: listening on #{options[:path]}"
      output.flush
      daemon.serve
      daemon.close
      EXIT_OK
    end

    # Returns the socket and workspace options, or nil after printing the error.
    private def self.parse_server_args(args : Array(String), error : IO) : NamedTuple(path: String, workspace: String)?
      values = parse_server_values(args, error)
      return unless values
      workspace = server_workspace(values[1], error)
      return unless workspace
      {path: values[0] || Server.default_socket, workspace: workspace}
    end

    private def self.parse_server_values(args : Array(String), error : IO) : Tuple(String?, String?)?
      path = workspace = nil
      index = 0
      while index < args.size
        arg = args[index]
        unless arg == "--socket" || arg == "--workspace" || arg == "--format"
          return server_error(error, "unknown option #{arg}")
        end
        return server_error(error, "#{arg} requires a value") if index + 1 >= args.size
        value = args[index + 1]
        case arg
        when "--socket"
          path = value
        when "--workspace"
          workspace = value
        when "--format"
          return server_error(error, "unknown format #{value}") if value != "json"
        end
        index += 2
      end
      {path, workspace}
    end

    private def self.server_workspace(value : String?, error : IO) : String?
      return Diagnostics::Verifier.project_dir unless value
      return server_error(error, "workspace #{value} is not a directory") unless Dir.exists?(value)
      File.expand_path(value)
    end

    private def self.server_error(error : IO, message : String) : Nil
      error.puts "tartan server: #{message}"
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
      if args.includes?("--help") || args.includes?("-h")
        output.print CACHE_USAGE
        return EXIT_OK
      end
      format = cache_stats_format(args, error)
      return EXIT_ERROR unless format
      stored = Cache.entries
      oldest = stored.first?
      if format == "json"
        output.puts cache_stats_json(stored, oldest)
      else
        print_cache_stats(stored, oldest, output)
      end
      EXIT_OK
    end

    private def self.cache_stats_format(args : Array(String), error : IO) : String?
      format = "text"
      index = 0
      while index < args.size
        return cache_option_error(error, "unknown option #{args[index]}") unless args[index] == "--format"
        index += 1
        return cache_option_error(error, "--format requires a value") if index >= args.size
        format = args[index]
        index += 1
      end
      return cache_option_error(error, "unknown format #{format}") unless {"text", "json"}.includes?(format)
      format
    end

    private def self.cache_option_error(error : IO, message : String) : Nil
      cache_error(error, message)
      nil
    end

    private def self.print_cache_stats(stored : Array(Cache::Entry), oldest : Cache::Entry?, output : IO) : Nil
      output.puts "tartan cache stats"
      output.puts "  directory  #{Cache.dir}"
      output.puts "  entries    #{stored.size}"
      output.puts "  size       #{stored.sum(&.size)}"
      output.puts "  oldest     #{oldest ? oldest.modified.to_s : "-"}"
    end

    private def self.cache_stats_json(stored : Array(Cache::Entry), oldest : Cache::Entry?) : String
      JSON.build do |json|
        json.object do
          json.field "version", 1
          json.field "directory", Cache.dir
          json.field "entries", stored.size
          json.field "size", stored.sum(&.size)
          json.field "oldest", oldest.try(&.modified.to_s)
        end
      end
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
      return cache_error(error, "unknown format #{options.format}") unless {"text", "json"}.includes?(options.format)
      removed = Cache.prune(options.older_than, options.max_bytes)
      if options.format == "json"
        output.puts cache_prune_json(removed)
      else
        print_cache_prune(removed, output)
      end
      EXIT_OK
    end

    private def self.print_cache_prune(removed : Array(Cache::Entry), output : IO) : Nil
      output.puts "tartan cache prune"
      output.puts "  removed    #{removed.size}"
      output.puts "  freed      #{removed.sum(&.size)}"
    end

    private def self.cache_prune_json(removed : Array(Cache::Entry)) : String
      JSON.build do |json|
        json.object do
          json.field "version", 1
          json.field "removed", removed.size
          json.field "freed", removed.sum(&.size)
        end
      end
    end

    private def self.parse_cache_prune_option(
      arg : String,
      value : String?,
      options : CacheOptions,
      error : IO,
    ) : Int32?
      case arg
      when "--format"
        return cache_error(error, "--format requires a value") unless value
        options.format = value
      when "--older-than", "--max-size"
        return cache_prune_limit(arg, value, options, error)
      else
        return cache_error(error, "unknown option #{arg}")
      end
      nil
    end

    private def self.cache_prune_limit(arg : String, value : String?, options : CacheOptions, error : IO) : Int32?
      if arg == "--older-than"
        span = age_span(value)
        return cache_error(error, "--older-than requires a positive number of days") unless span
        options.older_than = span
      else
        bytes = value ? parse_size(value) : nil
        return cache_error(error, "--max-size requires a positive size") unless bytes
        options.max_bytes = bytes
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

    class CAuditOptions
      getter paths = [] of String
      getter includes = [] of String
      property compile_commands : String?
      property format = "text"
      property declarations : String?
    end

    private def self.c_audit(args : Array(String), output : IO, error : IO) : Int32
      if args.includes?("-h") || args.includes?("--help")
        output.print C_AUDIT_USAGE
        return EXIT_OK
      end
      options = parse_c_audit_args(args, error) || return EXIT_ERROR
      unless options.format == "text" || options.format == "json"
        error.puts "tartan c-audit: unknown format #{options.format}"
        return EXIT_ERROR
      end
      if options.paths.empty?
        error.puts "tartan c-audit: no input paths"
        return EXIT_ERROR
      end
      loaded = load_c_audit_declarations(options, error)
      return EXIT_ERROR unless loaded[:ok]
      report = Tartan::Frontends::CrubyC.audit(options.paths, c_audit_includes(options), loaded[:set])
      c_audit_output(report, options.format, output)
      report.findings? ? EXIT_REFUTED : EXIT_OK
    end

    private def self.c_audit_includes(options : CAuditOptions) : Array(String)
      includes = options.includes.dup
      if database = options.compile_commands
        options.paths.each { |path| includes.concat(Frontends::CrubyC::Parser.read_compile_database(database, path)) }
      end
      includes
    end

    private def self.c_audit_output(
      report : Tartan::Frontends::CrubyC::Report,
      format : String,
      output : IO,
    ) : Nil
      if format == "json"
        output.puts JSON.build { |json| json_c_audit(json, report) }
      else
        c_audit_text(report, output)
      end
    end

    private def self.parse_c_audit_args(args : Array(String), error : IO) : CAuditOptions?
      options = CAuditOptions.new
      index = 0
      while index < args.size
        consumed = parse_c_audit_flag(args, index, options, error)
        return unless consumed
        if consumed == 0
          arg = args[index]
          if arg.starts_with?("-")
            error.puts "tartan c-audit: unknown option #{arg}"
            return
          end
          options.paths << arg
          index += 1
        else
          index += consumed
        end
      end
      options
    end

    private def self.parse_c_audit_flag(args : Array(String), index : Int32, options : CAuditOptions, error : IO) : Int32?
      arg = args[index]
      case arg
      when "--format"
        value = c_audit_value(args, index, arg, error) || return
        options.format = value
        2
      when "--include"
        value = c_audit_value(args, index, arg, error) || return
        options.includes << value
        2
      when "--declarations", "--compile-commands"
        value = c_audit_value(args, index, arg, error) || return
        arg == "--declarations" ? options.declarations = value : options.compile_commands = value
        2
      else
        0
      end
    end

    private def self.load_c_audit_declarations(
      options : CAuditOptions,
      error : IO,
    ) : NamedTuple(ok: Bool, set: Contracts::Declarations::Set?)
      path = options.declarations
      return {ok: true, set: nil} unless path
      {ok: true, set: Contracts::Declarations.load(path)}
    rescue ex : Contracts::Error
      error.puts "tartan c-audit: #{ex.message}"
      {ok: false, set: nil}
    end

    private def self.c_audit_value(args : Array(String), index : Int32, flag : String, error : IO) : String?
      value = args[index + 1]?
      error.puts "tartan c-audit: #{flag} requires a value" unless value
      value
    end

    private def self.json_c_audit(json : JSON::Builder, report : Tartan::Frontends::CrubyC::Report) : Nil
      json.object do
        json.field "version", 1
        json.field "findings" do
          json.array { report.findings.each(&.to_json(json)) }
        end
        json.field "cutoffs" do
          json.array { report.files.each { |file| file.cutoffs.each(&.to_json(json)) } }
        end
        json.field "functions" do
          json.array do
            report.files.each do |file|
              file.functions.each { |function| write_c_audit_function(json, function) }
            end
          end
        end
      end
    end

    private def self.write_c_audit_function(
      json : JSON::Builder,
      function : Tartan::Frontends::CrubyC::LowFunction,
    ) : Nil
      json.object do
        json.field "name", function.name
        json.field "file", function.span.try(&.file)
        json.field "contract", function.contract.try(&.return_type.to_lean)
        json.field "checks" do
          json.array { function.checks.each { |check| write_c_audit_check(json, check) } }
        end
        json.field "accesses" do
          json.array { function.accesses.each { |access| write_c_audit_access(json, access) } }
        end
      end
    end

    private def self.write_c_audit_check(
      json : JSON::Builder,
      check : Tartan::Frontends::CrubyC::LowCheck,
    ) : Nil
      json.object do
        json.field "name", check.name
        json.field "variable", check.variable
        json.field "line", check.span.start_line
        write_c_audit_facts(json, check.facts)
      end
    end

    private def self.write_c_audit_access(
      json : JSON::Builder,
      access : Tartan::Frontends::CrubyC::LowFieldAccess,
    ) : Nil
      json.object do
        json.field "operation", access.operation
        json.field "variable", access.variable
        json.field "line", access.span.start_line
        write_c_audit_facts(json, access.facts)
      end
    end

    private def self.write_c_audit_facts(
      json : JSON::Builder,
      facts : Array(Tartan::Frontends::CrubyC::PathFact),
    ) : Nil
      json.field "facts" do
        json.array { facts.each(&.to_json(json)) }
      end
    end

    private def self.c_audit_text(report : Tartan::Frontends::CrubyC::Report, output : IO) : Nil
      report.findings.each do |finding|
        output.puts "#{finding.span}: #{finding.function}: #{finding.message}"
      end
      report.files.each do |file|
        file.cutoffs.each { |cutoff| output.puts "#{file.path}: #{cutoff.reason.to_token}: #{cutoff.message}" }
      end
      output.puts "No missing type checks." if report.findings.empty? && report.files.all?(&.cutoffs.empty?)
    end

    class CVerifyOptions
      getter paths = [] of String
      getter includes = [] of String
      getter header_includes = [] of String
      property compile_commands : String?
      property format = "text"
      property platform : String? = nil

      def width : Backends::Lean4::CrubyEmitter::Width
        if platform = @platform
          return Backends::Lean4::CrubyEmitter::Width.parse(platform) || Backends::Lean4::CrubyEmitter::Width::W64
        end
        bits = Frontends::CrubyC::Parser.pointer_bits
        bits && bits <= 32 ? Backends::Lean4::CrubyEmitter::Width::W32 : Backends::Lean4::CrubyEmitter::Width::W64
      end
    end

    private def self.c_verify(args : Array(String), output : IO, error : IO) : Int32
      if args.includes?("-h") || args.includes?("--help")
        output.print C_VERIFY_USAGE
        return EXIT_OK
      end
      options = parse_c_verify_args(args, error) || return EXIT_ERROR
      unless options.format == "text" || options.format == "json"
        error.puts "tartan c-verify: unknown format #{options.format}"
        return EXIT_ERROR
      end
      if options.paths.empty?
        error.puts "tartan c-verify: no input paths"
        return EXIT_ERROR
      end
      c_verify_run(options, output, error)
    end

    private def self.c_verify_run(options : CVerifyOptions, output : IO, error : IO) : Int32
      lake = Process.find_executable("lake")
      unless lake
        error.puts "tartan c-verify: lake is not on PATH"
        return EXIT_ERROR
      end
      results = begin
        Diagnostics::CrubyVerifier.check(options.paths, c_verify_includes(options), lake, width: options.width, headers: options.header_includes)
      rescue ex : Frontends::CrubyC::ParseError
        error.puts "tartan c-verify: #{ex.message}"
        return EXIT_ERROR
      end
      if options.format == "json"
        output.puts JSON.build { |json| json_c_verify(json, results) }
      else
        c_verify_text(results, output)
      end
      c_verify_exit(results)
    end

    private def self.c_verify_includes(options : CVerifyOptions) : Array(String)
      includes = options.includes.dup
      if database = options.compile_commands
        options.paths.each { |path| includes.concat(Frontends::CrubyC::Parser.read_compile_database(database, path)) }
      end
      includes
    end

    private def self.c_verify_exit(results : Array(Diagnostics::CrubyVerifier::Result)) : Int32
      if results.any?(&.verdict.refuted?)
        EXIT_REFUTED
      elsif results.any?(&.verdict.cutoff?)
        EXIT_UNPROVEN_ASSUMPTIONS
      else
        EXIT_OK
      end
    end

    private def self.parse_c_verify_args(args : Array(String), error : IO) : CVerifyOptions?
      options = CVerifyOptions.new
      index = 0
      while index < args.size
        consumed = parse_c_verify_flag(args, index, options, error)
        return unless consumed
        if consumed == 0
          arg = args[index]
          if arg.starts_with?("-")
            error.puts "tartan c-verify: unknown option #{arg}"
            return
          end
          options.paths << arg
          index += 1
        else
          index += consumed
        end
      end
      options
    end

    private def self.parse_c_verify_flag(args : Array(String), index : Int32, options : CVerifyOptions, error : IO) : Int32?
      arg = args[index]
      return 0 unless arg.in?("--format", "--include", "--include-dir", "--platform", "--compile-commands")

      value = args[index + 1]?
      unless value
        error.puts "tartan c-verify: #{arg} requires a value"
        return
      end
      return unless set_c_verify_flag(arg, value, options, error)

      2
    end

    private def self.set_c_verify_flag(arg : String, value : String, options : CVerifyOptions, error : IO) : Bool
      case arg
      when "--platform"
        unless Backends::Lean4::CrubyEmitter::Width.parse(value)
          error.puts "tartan c-verify: unknown platform #{value} (expected lp64, llp64 or ilp32)"
          return false
        end
        options.platform = value
      when "--format"
        options.format = value
      when "--compile-commands"
        options.compile_commands = value
      when "--include-dir"
        options.header_includes << value
      else
        options.includes << value
      end
      true
    end

    private def self.c_verify_text(results : Array(Diagnostics::CrubyVerifier::Result), output : IO) : Nil
      results.each do |result|
        label = result.shape == "bounds" ? "element bound" : "clamp bound"
        line = String.build do |io|
          io << "#{result.span}: #{result.function}: #{label} #{result.verdict.to_token}"
          io << " (cached)" if result.cached?
          if witness = result.witness
            io << " (orig=#{witness.orig}, pos=#{witness.pos}, len=#{witness.len})"
          elsif bounds = result.bounds_witness
            io << " (index=#{bounds[:index]}, len=#{bounds[:length]})"
          elsif reason = result.reason
            io << " (#{reason})"
          end
        end
        output.puts line
      end
      output.puts "No length clamps found." if results.empty?
    end

    private def self.json_c_verify(json : JSON::Builder, results : Array(Diagnostics::CrubyVerifier::Result)) : Nil
      json.object do
        json.field "version", 1
        json.field "results" do
          json.array { results.each { |result| write_c_verify_result(json, result) } }
        end
      end
    end

    private def self.write_c_verify_result(json : JSON::Builder, result : Diagnostics::CrubyVerifier::Result) : Nil
      json.object do
        json.field "file", result.file
        json.field "line", result.span.start_line
        json.field "column", result.span.start_column
        json.field "function", result.function
        json.field "shape", result.shape
        json.field "verdict", result.verdict.to_token
        json.field "cached", true if result.cached?
        if headers = result.headers
          json.field "headers", headers
        end
        write_c_verify_witness(json, result)
        json.field "reason", result.reason if result.reason
      end
    end

    private def self.write_c_verify_witness(json : JSON::Builder, result : Diagnostics::CrubyVerifier::Result) : Nil
      if witness = result.witness
        json.field "witness" do
          json.object do
            json.field "orig", witness.orig
            json.field "pos", witness.pos
            json.field "len", witness.len
          end
        end
      elsif bounds = result.bounds_witness
        json.field "witness" do
          json.object do
            json.field "index", bounds[:index]
            json.field "len", bounds[:length]
          end
        end
      end
    end

    class LawOptions
      getter paths = [] of String
      property format = "text"
    end

    private def self.law(args : Array(String), output : IO, error : IO) : Int32
      if args.includes?("-h") || args.includes?("--help")
        output.print LAW_USAGE
        return EXIT_OK
      end
      options = parse_law_args(args, error) || return EXIT_ERROR
      unless options.format == "text" || options.format == "json"
        error.puts "tartan law: unknown format #{options.format}"
        return EXIT_ERROR
      end
      if options.paths.empty?
        error.puts "tartan law: no input paths"
        return EXIT_ERROR
      end
      law_run(options, output, error)
    end

    private def self.law_run(options : LawOptions, output : IO, error : IO) : Int32
      lake = Process.find_executable("lake")
      unless lake
        error.puts "tartan law: lake is not on PATH"
        return EXIT_ERROR
      end
      results = begin
        Diagnostics::LawVerifier.check(options.paths, lake)
      rescue ex : Laws::LawError
        error.puts "tartan law: #{ex.message}"
        return EXIT_ERROR
      rescue ex : IO::Error
        error.puts "tartan law: #{ex.message}"
        return EXIT_ERROR
      end
      if options.format == "json"
        output.puts JSON.build { |json| json_law(json, results) }
      else
        law_text(results, output)
      end
      results.any?(&.verdict.refuted?) ? EXIT_REFUTED : (results.any?(&.verdict.cutoff?) ? EXIT_ERROR : EXIT_OK)
    end

    private def self.parse_law_args(args : Array(String), error : IO) : LawOptions?
      options = LawOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        if arg == "--format"
          value = args[index + 1]?
          error.puts "tartan law: --format requires a value" unless value
          return unless value
          options.format = value
          index += 2
        elsif arg.starts_with?("-")
          error.puts "tartan law: unknown option #{arg}"
          return
        else
          options.paths << arg
          index = index + 1
        end
      end
      options
    end

    private def self.law_text(results : Array(Diagnostics::LawVerifier::Result), output : IO) : Nil
      results.each do |result|
        line = "#{result.file}:#{result.line}: law #{result.name}: #{result.verdict.to_token}"
        if witness = result.witness
          pairs = witness.map { |param, value| "#{param} = #{value}" }.join(", ")
          line += " (#{pairs})"
        elsif reason = result.reason
          line += " (#{reason})"
        end
        output.puts line
      end
    end

    private def self.json_law(json : JSON::Builder, results : Array(Diagnostics::LawVerifier::Result)) : Nil
      json.object do
        json.field "version", 1
        json.field "results" do
          json.array { results.each { |result| write_law_result(json, result) } }
        end
      end
    end

    private def self.write_law_result(json : JSON::Builder, result : Diagnostics::LawVerifier::Result) : Nil
      json.object do
        json.field "file", result.file
        json.field "line", result.line
        json.field "name", result.name
        json.field "verdict", result.verdict.to_token
        if witness = result.witness
          json.field "witness" do
            json.object { witness.each { |param, value| json.field param, value } }
          end
        end
        json.field "reason", result.reason if result.reason
      end
    end

    class ZjitAuditOptions
      getter paths = [] of String
      property format = "text"
    end

    private def self.zjit_audit(args : Array(String), output : IO, error : IO) : Int32
      if args.includes?("-h") || args.includes?("--help")
        output.print ZJIT_AUDIT_USAGE
        return EXIT_OK
      end
      options = parse_zjit_audit_args(args, error) || return EXIT_ERROR
      unless options.format == "text" || options.format == "json"
        error.puts "tartan zjit-audit: unknown format #{options.format}"
        return EXIT_ERROR
      end
      if options.paths.empty?
        error.puts "tartan zjit-audit: no input paths"
        return EXIT_ERROR
      end
      report = zjit_audit_report(options.paths, error) || return EXIT_ERROR
      if options.format == "json"
        output.puts JSON.build { |json| json_zjit_audit(json, report) }
      else
        zjit_audit_text(report, output)
      end
      report.candidates? ? EXIT_REFUTED : EXIT_OK
    end

    private def self.parse_zjit_audit_args(args : Array(String), error : IO) : ZjitAuditOptions?
      options = ZjitAuditOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        if arg == "--format"
          value = args[index + 1]?
          return zjit_audit_error(error, "--format requires a value") unless value
          options.format = value
          index += 2
        elsif arg.starts_with?("-")
          return zjit_audit_error(error, "unknown option #{arg}")
        else
          options.paths << arg
          index += 1
        end
      end
      options
    end

    private def self.zjit_audit_error(error : IO, message : String) : Nil
      error.puts "tartan zjit-audit: #{message}"
    end

    private def self.zjit_audit_report(
      paths : Array(String),
      error : IO,
    ) : Tartan::Frontends::ZJIT::Report?
      functions = [] of Tartan::Frontends::ZJIT::Function
      candidates = [] of Tartan::Frontends::ZJIT::Candidate
      paths.each do |path|
        report = Tartan::Frontends::ZJIT.audit_file(path)
        functions.concat(report.functions)
        candidates.concat(report.candidates)
      rescue ex : Tartan::Frontends::ZJIT::ParseError
        error.puts "tartan zjit-audit: #{ex.message}"
        return
      end
      Tartan::Frontends::ZJIT::Report.new(functions, candidates)
    end

    private def self.json_zjit_audit(
      json : JSON::Builder,
      report : Tartan::Frontends::ZJIT::Report,
    ) : Nil
      json.object do
        json.field "version", 1
        json.field "functions" do
          json.array do
            report.functions.each { |function| write_zjit_function(json, function) }
          end
        end
        json.field "candidates" do
          json.array { report.candidates.each(&.to_json(json)) }
        end
      end
    end

    private def self.write_zjit_function(
      json : JSON::Builder,
      function : Tartan::Frontends::ZJIT::Function,
    ) : Nil
      json.object do
        json.field "name", function.name
        json.field "file", function.file
        json.field "line", function.source_line
        json.field "blocks", function.blocks.size
        json.field "instructions", function.instructions.size
      end
    end

    private def self.zjit_audit_text(report : Tartan::Frontends::ZJIT::Report, output : IO) : Nil
      report.candidates.each do |candidate|
        output.puts "#{candidate.file}:#{candidate.source_line}: #{candidate.function}: #{candidate.message} (dump line #{candidate.dump_line})"
        output.puts "  repro: #{candidate.repro}"
      end
      output.puts "No ZJIT soundness candidates." unless report.candidates?
    end

    class YarvAuditOptions
      getter paths = [] of String
      property format = "text"
      property declarations_path : String? = nil
      property dump_path : String? = nil
    end

    private def self.yarv_audit(args : Array(String), output : IO, error : IO, input : IO) : Int32
      if args.includes?("-h") || args.includes?("--help")
        output.print YARV_AUDIT_USAGE
        return EXIT_OK
      end
      options = parse_yarv_audit_args(args, error) || return EXIT_ERROR
      return yarv_audit_error(error, "unknown format #{options.format}") unless {"text", "json"}.includes?(options.format)
      declarations = options.declarations_path.try { |path| declarations(path, input) }
      return EXIT_ERROR if options.declarations_path && declarations.nil?
      report = yarv_audit_report(options, declarations, error) || return EXIT_ERROR
      output.print options.format == "json" ? report.to_json + "\n" : report.to_text
      report.exit_code
    rescue ex : Frontends::YARV::Error | Frontends::YARV::ParseError | Contracts::Error | File::Error | IO::Error
      error.puts "tartan yarv-audit: #{ex.message}"
      EXIT_ERROR
    end

    private def self.yarv_audit_report(
      options : YarvAuditOptions,
      declarations : Contracts::Declarations::Set?,
      error : IO,
    ) : Frontends::YARV::Report?
      if dump_path = options.dump_path
        return Frontends::YARV.audit_dump(dump_path, declarations)
      end
      files = options.paths.flat_map { |path| yarv_audit_files(path) }
      if files.empty?
        yarv_audit_error(error, "expected at least one Ruby source path")
        return
      end
      reports = files.map { |file| Frontends::YARV.audit_file(file, declarations) }
      reports.reduce { |left, right| left.merge(right) }
    end

    private def self.yarv_audit_files(path : String) : Array(String)
      return Dir.glob(File.join(path, "**", "*.rb")).sort if File.directory?(path)
      [path]
    end

    private def self.parse_yarv_audit_args(args : Array(String), error : IO) : YarvAuditOptions?
      options = YarvAuditOptions.new
      index = 0
      while index < args.size
        index, problem = yarv_audit_arg(args, index, options)
        if problem
          error.puts "tartan yarv-audit: #{problem}"
          return
        end
      end
      options
    end

    class YjitAuditOptions
      getter paths = [] of String
      property format = "text"
    end

    private def self.yjit_audit(args : Array(String), output : IO, error : IO) : Int32
      if args.includes?("-h") || args.includes?("--help")
        output.print YJIT_AUDIT_USAGE
        return EXIT_OK
      end
      options = parse_yjit_audit_args(args, error) || return EXIT_ERROR
      unless options.format == "text" || options.format == "json"
        error.puts "tartan yjit-audit: unknown format #{options.format}"
        return EXIT_ERROR
      end
      if options.paths.empty?
        error.puts "tartan yjit-audit: no input logs"
        return EXIT_ERROR
      end
      report = yjit_audit_report(options.paths, error) || return EXIT_ERROR
      if options.format == "json"
        output.puts JSON.build { |json| json_yjit_audit(json, report) }
      else
        yjit_audit_text(report, output)
      end
      report.candidates? ? EXIT_REFUTED : EXIT_OK
    end

    private def self.parse_yjit_audit_args(args : Array(String), error : IO) : YjitAuditOptions?
      options = YjitAuditOptions.new
      index = 0
      while index < args.size
        arg = args[index]
        if arg == "--format"
          value = args[index + 1]?
          return yjit_audit_error(error, "--format requires a value") unless value
          options.format = value
          index += 2
        elsif arg.starts_with?("-")
          return yjit_audit_error(error, "unknown option #{arg}")
        else
          options.paths << arg
          index += 1
        end
      end
      options
    end

    private def self.yarv_audit_arg(args : Array(String), index : Int32, options : YarvAuditOptions) : Tuple(Int32, String?)
      arg = args[index]
      return yarv_audit_value(args, index, options) if yarv_audit_option?(arg)
      return {index + 1, "unknown option #{arg}"} if arg.starts_with?("-")
      options.paths << arg
      {index + 1, nil}
    end

    private def self.yarv_audit_option?(arg : String) : Bool
      %w[--format --declarations --dump].any? { |name| arg == name || arg.starts_with?("#{name}=") }
    end

    private def self.yarv_audit_value(args : Array(String), index : Int32, options : YarvAuditOptions) : Tuple(Int32, String?)
      arg = args[index]
      if arg.includes?('=')
        name, value = arg.split('=', 2)
        step = 1
      else
        name = arg
        value = args[index + 1]?
        step = 2
      end
      return {index, "#{name} requires a value"} if value.nil? || value.empty?
      case name
      when "--format"       then options.format = value
      when "--declarations" then options.declarations_path = value
      else                       options.dump_path = value
      end
      {index + step, nil}
    end

    private def self.yarv_audit_error(error : IO, message : String) : Int32
      error.puts "tartan yarv-audit: #{message}"
      EXIT_ERROR
    end

    private def self.yjit_audit_error(error : IO, message : String) : Nil
      error.puts "tartan yjit-audit: #{message}"
    end

    private def self.yjit_audit_report(
      paths : Array(String),
      error : IO,
    ) : Tartan::Frontends::YJIT::Report?
      reports = [] of Tartan::Frontends::YJIT::Report
      paths.each do |path|
        reports << Tartan::Frontends::YJIT.audit_file(path)
      rescue ex : Tartan::Frontends::YJIT::ParseError
        error.puts "tartan yjit-audit: #{ex.message}"
        return
      end
      return reports.first if reports.size == 1
      merge_yjit_reports(reports, paths.join(", "))
    end

    private def self.merge_yjit_reports(
      reports : Array(Tartan::Frontends::YJIT::Report),
      log : String,
    ) : Tartan::Frontends::YJIT::Report
      functions = reports.flat_map(&.functions).uniq! { |function| {function.name, function.file, function.line} }
      blocks = reports.flat_map(&.blocks)
      side_exits = reports.flat_map(&.side_exits)
      candidates = reports.flat_map(&.candidates)
      Tartan::Frontends::YJIT::Report.new(
        log,
        functions,
        blocks,
        side_exits,
        candidates,
        reports.sum(&.compile_events),
        reports.sum(&.invalidations),
        reports.sum(&.side_exit_count),
        reports.sum(&.unparsed),
      )
    end

    private def self.json_yjit_audit(
      json : JSON::Builder,
      report : Tartan::Frontends::YJIT::Report,
    ) : Nil
      json.object do
        json.field "version", 1
        json.field "log", report.log
        write_yjit_array(json, "functions", report.functions)
        write_yjit_array(json, "blocks", report.blocks)
        write_yjit_array(json, "side_exits", report.side_exits)
        json.field "compile_events", report.compile_events
        json.field "invalidations", report.invalidations
        json.field "side_exit_count", report.side_exit_count
        json.field "unparsed", report.unparsed
        write_yjit_array(json, "candidates", report.candidates)
      end
    end

    private def self.write_yjit_array(json : JSON::Builder, name : String, entries : Array(T)) : Nil forall T
      json.field name do
        json.array { entries.each(&.to_json(json)) }
      end
    end

    private def self.yjit_audit_text(report : Tartan::Frontends::YJIT::Report, output : IO) : Nil
      report.candidates.each do |candidate|
        output.puts "#{candidate.file}:#{candidate.line}: #{candidate.name}: #{candidate.message}"
        output.puts "  repro: #{candidate.repro}"
      end
      output.puts "No YJIT audit candidates." unless report.candidates?
      output.puts "yjit-audit: #{report.functions.size} functions, #{report.blocks.size} blocks, " \
                  "#{report.compile_events} compile events, #{report.invalidations} invalidations, " \
                  "#{report.side_exit_count} side-exit samples, #{report.unparsed} unparsed lines"
    end

    private def self.doctor(args : Array(String), output : IO, error : IO) : Int32
      if args.includes?("--help") || args.includes?("-h")
        output.print DOCTOR_USAGE
        return EXIT_OK
      end
      format = doctor_format(args, error)
      return EXIT_ERROR unless format
      executable = Process.executable_path || "unknown"
      tools = doctor_tools
      ok = tools.all? { |(_, path, _, required)| path || !required }
      if format == "json"
        output.puts doctor_json(executable, tools, ok)
      else
        print_doctor(executable, tools, ok, output)
      end
      ok ? EXIT_OK : EXIT_ERROR
    end

    private def self.doctor_format(args : Array(String), error : IO) : String?
      format = "text"
      index = 0
      while index < args.size
        return doctor_option_error(error, "unknown option #{args[index]}") unless args[index] == "--format"
        index += 1
        return doctor_option_error(error, "--format requires a value") if index >= args.size
        format = args[index]
        index += 1
      end
      return doctor_option_error(error, "unknown format #{format}") unless {"text", "json"}.includes?(format)
      format
    end

    private def self.doctor_option_error(error : IO, message : String) : Nil
      error.puts "tartan doctor: #{message}"
    end

    # libprism is built once into .cache/prism by scripts/build_prism.sh, so
    # the check is the pinned archive rather than a binary on PATH.  The
    # version matches the pin in that script.
    PRISM_VERSION = "2.2.0"
    COMPILERS     = %w[cc clang gcc]

    # doctor runs from an installed binary as well as from a checkout.  A
    # released binary links prism statically and already contains the Crystal
    # code, so only a checkout needs the build tools.
    private def self.source_checkout? : Bool
      File.exists?("shard.yml") && File.exists?("src/tartan/main.cr")
    end

    private def self.doctor_tools : Array(Tuple(String, String?, String?, Bool))
      tools = [] of Tuple(String, String?, String?, Bool)
      checkout = source_checkout?
      {"lean", "lake", "elan"}.each do |tool|
        path = Process.find_executable(tool)
        tools << {tool, path, path ? tool_version(path) : nil, true}
      end
      compiler = COMPILERS.compact_map { |name| Process.find_executable(name) }.first?
      tools << {"cc", compiler, compiler ? tool_version(compiler) : nil, checkout}
      clang_name = ENV["TARTAN_CLANG"]? || "clang"
      clang = Process.find_executable(clang_name)
      tools << {"clang", clang, clang ? tool_version(clang) : nil, false}
      prism = prism_archive
      tools << {"prism", prism, prism ? PRISM_VERSION : nil, checkout}
      tools
    end

    private def self.prism_archive : String?
      project = Diagnostics::Verifier.project_dir
      {".", project, File.join(project, "..")}.each do |root|
        path = File.expand_path(File.join(root, ".cache", "prism", PRISM_VERSION, "lib", "libprism.a"))
        return path if File.exists?(path)
      end
      nil
    end

    private def self.print_doctor(
      executable : String,
      tools : Array(Tuple(String, String?, String?, Bool)),
      ok : Bool,
      output : IO,
    ) : Nil
      output.puts "TARTAN doctor"
      output.puts "  crystal #{Crystal::VERSION} (#{executable})"
      tools.each do |(tool, path, version, required)|
        if path
          output.puts "  #{tool.ljust(7)} #{version} (#{path})"
        elsif required
          output.puts "  #{tool.ljust(7)} missing"
        else
          output.puts "  #{tool.ljust(7)} missing (optional)"
        end
      end
      output.puts(ok ? "Toolchain OK." : "Toolchain incomplete.")
    end

    private def self.doctor_json(
      executable : String,
      tools : Array(Tuple(String, String?, String?, Bool)),
      ok : Bool,
    ) : String
      JSON.build do |json|
        json.object do
          json.field "version", 1
          json.field "ok", ok
          json.field "crystal", Crystal::VERSION
          json.field "executable", executable
          json.field "tools" do
            json.array { tools.each { |tool| write_doctor_tool(json, tool) } }
          end
        end
      end
    end

    private def self.write_doctor_tool(json : JSON::Builder, tool : Tuple(String, String?, String?, Bool)) : Nil
      name, path, version, required = tool
      json.object do
        json.field "name", name
        json.field "version", version
        json.field "path", path
        json.field "required", required
      end
    end

    private def self.tool_version(path : String) : String
      output = IO::Memory.new
      status = Process.run(path, ["--version"], output: output, error: output)
      return "unknown" unless status.success?

      output.to_s.lines.first?.to_s.strip
    rescue
      "unknown"
    end

    # Parsed options for the `declarations` command.
    class DeclarationsOptions
      property output_path : String?
      property manifest_path : String?
      property gem : String?
      property gem_version : String?
      getter paths = [] of String
    end

    private def self.declarations(args : Array(String), output : IO, error : IO) : Int32
      if args.includes?("-h") || args.includes?("--help")
        output.print DECLARATIONS_USAGE
        return EXIT_OK
      end
      options = parse_declarations_args(args, error) || return EXIT_ERROR
      if options.paths.empty?
        error.puts "tartan declarations: expected at least one .rbs, .rbi or directory path"
        return EXIT_ERROR
      end
      result = Contracts::Converter.convert_paths(options.paths, options.gem, options.gem_version)
      result.diagnostics.each { |diagnostic| error.puts diagnostic.to_s }
      return EXIT_ERROR unless write_declarations_outputs(result, options, output, error)
      result.success? ? EXIT_OK : EXIT_REFUTED
    rescue ex : Contracts::Error | File::Error
      error.puts "tartan declarations: #{ex.message}"
      EXIT_ERROR
    end

    private def self.write_declarations_outputs(
      result : Contracts::Converter::Result,
      options : DeclarationsOptions,
      output : IO,
      error : IO,
    ) : Bool
      return false unless write_declarations(result.document, options.output_path, output, error)
      path = options.manifest_path
      return true unless path
      write_declarations(result.manifest, path, output, error)
    end

    private def self.parse_declarations_args(args : Array(String), error : IO) : DeclarationsOptions?
      options = DeclarationsOptions.new
      index = 0
      while index < args.size
        step = parse_declarations_arg(args, index, options, error)
        return unless step
        index += step
      end
      options
    end

    private def self.parse_declarations_arg(
      args : Array(String),
      index : Int32,
      options : DeclarationsOptions,
      error : IO,
    ) : Int32?
      arg = args[index]
      if step = declaration_option(arg, args[index + 1]?, options, error)
        return step
      end
      return unknown_declaration_option(arg, error) if arg.starts_with?("-")
      options.paths << arg
      1
    end

    private def self.declaration_option(
      arg : String,
      next_arg : String?,
      options : DeclarationsOptions,
      error : IO,
    ) : Int32?
      return declaration_output(next_arg, arg, options, error, 2) if arg == "-o" || arg == "--output"
      return declaration_output(arg["--output=".size..], arg, options, error, 1) if arg.starts_with?("--output=")
      return declaration_manifest(next_arg, arg, options, error, 2) if arg == "--manifest"
      return declaration_manifest(arg["--manifest=".size..], arg, options, error, 1) if arg.starts_with?("--manifest=")
      if arg == "--gem" || arg == "--gem-version"
        return declaration_gem(next_arg, arg, options, error, 2)
      end
      return declaration_gem(arg["--gem=".size..], "--gem", options, error, 1) if arg.starts_with?("--gem=")
      if arg.starts_with?("--gem-version=")
        return declaration_gem(arg["--gem-version=".size..], "--gem-version", options, error, 1)
      end
      nil
    end

    private def self.declaration_output(
      value : String?,
      arg : String,
      options : DeclarationsOptions,
      error : IO,
      step : Int32,
    ) : Int32?
      if value.nil? || value.empty?
        error.puts "tartan declarations: #{arg} requires a value"
        return
      end
      options.output_path = value
      step
    end

    private def self.declaration_manifest(
      value : String?,
      arg : String,
      options : DeclarationsOptions,
      error : IO,
      step : Int32,
    ) : Int32?
      if value.nil? || value.empty?
        error.puts "tartan declarations: #{arg} requires a value"
        return
      end
      options.manifest_path = value
      step
    end

    private def self.declaration_gem(
      value : String?,
      arg : String,
      options : DeclarationsOptions,
      error : IO,
      step : Int32,
    ) : Int32?
      if value.nil? || value.empty?
        error.puts "tartan declarations: #{arg} requires a value"
        return
      end
      if arg == "--gem"
        options.gem = value
      else
        options.gem_version = value
      end
      step
    end

    private def self.unknown_declaration_option(arg : String, error : IO) : Int32?
      error.puts "tartan declarations: unknown option #{arg}"
    end

    class RuntimeOptions
      property paths = [] of String
      property declarations_path : String?
      property format = "text"
      property? enforce = false
      property? fail_fast = false
      property baseline_path : String?
      property write_baseline_path : String?
      property samples = 5
      property depth = 2
      property? c_calls = false
      property? self_test = false
      property command = [] of String
    end

    private def self.runtime_command(args : Array(String), output : IO, error : IO, input : IO) : Int32
      if args.includes?("-h") || args.includes?("--help")
        output.print RUNTIME_USAGE
        return EXIT_OK
      end
      options = parse_runtime_args(args, error) || return EXIT_ERROR
      return Runtime.self_test(error) if options.self_test?
      if options.command.empty?
        error.puts "tartan runtime: expected a command after --"
        return EXIT_ERROR
      end
      options.paths << "." if options.paths.empty?
      request = Runtime::Request.new(
        options.command, options.paths, options.declarations_path, options.format,
        options.enforce?, options.fail_fast?, options.baseline_path, options.write_baseline_path,
        options.samples, options.depth, options.c_calls?,
      )
      Runtime.observe(request, output, error, input)
    end

    private def self.parse_runtime_args(args : Array(String), error : IO) : RuntimeOptions?
      options = RuntimeOptions.new
      index = parse_runtime_options(args, options, error)
      return unless index
      options.command = args[index..]
      options.command = options.command[1..] if options.command.first? == "--"
      validate_runtime_format(options, error)
    end

    private def self.parse_runtime_options(args : Array(String), options : RuntimeOptions, error : IO) : Int32?
      index = 0
      while index < args.size
        arg = args[index]
        break unless arg.starts_with?("-")
        break if arg == "--"
        value = runtime_inline_value(arg)
        name = value ? arg.split('=', 2)[0] : arg
        step = runtime_flag(args, index, name, value, options, error)
        return unless step
        index += step
      end
      index
    end

    private def self.runtime_inline_value(arg : String) : String?
      arg.includes?('=') ? arg.split('=', 2)[1] : nil
    end

    private def self.runtime_flag(
      args : Array(String),
      index : Int32,
      name : String,
      inline : String?,
      options : RuntimeOptions,
      error : IO,
    ) : Int32?
      return runtime_boolean_flag(name, options, error) if BOOLEAN_RUNTIME_FLAGS.includes?(name)
      runtime_value_flag(args, index, name, inline, options, error)
    end

    BOOLEAN_RUNTIME_FLAGS = ["--enforce", "--fail-fast", "--c-calls", "--self-test"]

    private def self.runtime_boolean_flag(name : String, options : RuntimeOptions, error : IO) : Int32?
      case name
      when "--enforce"   then options.enforce = true
      when "--fail-fast" then options.fail_fast = true
      when "--c-calls"   then options.c_calls = true
      when "--self-test" then options.self_test = true
      else
        error.puts "tartan runtime: unknown option #{name}"
        return
      end
      1
    end

    private def self.runtime_value_flag(
      args : Array(String),
      index : Int32,
      name : String,
      inline : String?,
      options : RuntimeOptions,
      error : IO,
    ) : Int32?
      unless VALUE_RUNTIME_FLAGS.includes?(name)
        error.puts "tartan runtime: unknown option #{name}"
        return
      end
      value = inline || args[index + 1]?
      if value.nil? || value.empty?
        error.puts "tartan runtime: #{name} requires a value"
        return
      end
      set_runtime_value(name, value, options, error)
      return if runtime_value_error?(name, value)
      inline ? 1 : 2
    end

    VALUE_RUNTIME_FLAGS = ["--paths", "--declarations", "--format", "--baseline", "--write-baseline", "--samples", "--depth"]

    private def self.set_runtime_value(name : String, value : String, options : RuntimeOptions, error : IO) : Nil
      case name
      when "--paths"          then options.paths << value
      when "--declarations"   then options.declarations_path = value
      when "--format"         then options.format = value
      when "--baseline"       then options.baseline_path = value
      when "--write-baseline" then options.write_baseline_path = value
      when "--samples"        then options.samples = parse_positive_int(value, name, error)
      when "--depth"          then options.depth = parse_nonnegative_int(value, name, error)
      end
    end

    private def self.runtime_value_error?(name : String, value : String) : Bool
      if name == "--samples"
        return value.to_i?.nil? || value.to_i <= 0
      end
      if name == "--depth"
        number = value.to_i?
        return number.nil? || number < 0
      end
      false
    end

    private def self.parse_positive_int(value : String, name : String, error : IO) : Int32
      number = value.to_i?
      if number.nil? || number <= 0
        error.puts "tartan runtime: #{name} expects a positive integer"
        return 5
      end
      number
    end

    private def self.parse_nonnegative_int(value : String, name : String, error : IO) : Int32
      number = value.to_i?
      if number.nil? || number < 0
        error.puts "tartan runtime: #{name} expects a non-negative integer"
        return 2
      end
      number
    end

    private def self.validate_runtime_format(options : RuntimeOptions, error : IO) : RuntimeOptions?
      return options if options.format == "text" || options.format == "json"
      error.puts "tartan runtime: unknown format #{options.format}"
      nil
    end

    private def self.write_declarations(document : String, path : String?, output : IO, error : IO) : Bool
      if path
        File.write(path, document + "\n")
      else
        output.puts document
      end
      true
    rescue ex : File::Error
      error.puts "tartan declarations: cannot write #{path}: #{ex.message}"
      false
    end

    # Parsed options for the `callers` command.
    class CallersOptions
      property declarations_path : String?
      property format : String = "text"
      getter paths = [] of String
    end

    private def self.callers(args : Array(String), output : IO, error : IO, input : IO) : Int32
      if args.includes?("-h") || args.includes?("--help")
        output.print CALLERS_USAGE
        return EXIT_OK
      end
      options = parse_callers_args(args, error) || return EXIT_ERROR
      run_callers(options, output, error, input)
    rescue ex : Callers::Error | Contracts::Error | Frontends::Syntax::Unsupported | Frontends::Syntax::ParseError | Frontends::Syntax::InternalError | File::Error | IO::Error
      error.puts "tartan callers: #{frontend_failure(ex)}"
      EXIT_ERROR
    end

    private def self.run_callers(
      options : CallersOptions,
      output : IO,
      error : IO,
      input : IO,
    ) : Int32
      return callers_error(error, "expected at least one Ruby or Crystal source path") if options.paths.empty?
      unless {"text", "json"}.includes?(options.format)
        return callers_error(error, "unknown format #{options.format}")
      end
      path = options.declarations_path
      return callers_error(error, "--declarations PATH is required") unless path
      declarations = declarations(path, input)
      return EXIT_ERROR unless declarations
      report = Callers.analyze(options.paths, declarations)
      output.print options.format == "json" ? report.to_json + "\n" : report.to_text
      report.exit_code
    end

    private def self.callers_error(error : IO, message : String) : Int32
      error.puts "tartan callers: #{message}"
      EXIT_ERROR
    end

    private def self.parse_callers_args(args : Array(String), error : IO) : CallersOptions?
      options = CallersOptions.new
      index = 0
      while index < args.size
        step = parse_callers_arg(args, index, options, error)
        return unless step
        index += step
      end
      options
    end

    private def self.parse_callers_arg(
      args : Array(String),
      index : Int32,
      options : CallersOptions,
      error : IO,
    ) : Int32?
      arg = args[index]
      return callers_value(args[index + 1]?, arg, options, error, 2) if arg == "--declarations" || arg == "--format"
      if arg.starts_with?("--declarations=")
        return callers_value(arg["--declarations=".size..], "--declarations", options, error, 1)
      end
      if arg.starts_with?("--format=")
        return callers_value(arg["--format=".size..], "--format", options, error, 1)
      end
      return callers_unknown(arg, error) if arg.starts_with?("-")
      options.paths << arg
      1
    end

    private def self.callers_value(
      value : String?,
      arg : String,
      options : CallersOptions,
      error : IO,
      step : Int32,
    ) : Int32?
      if value.nil? || value.empty?
        error.puts "tartan callers: #{arg} requires a value"
        return
      end
      if arg == "--format"
        options.format = value
      else
        options.declarations_path = value
      end
      step
    end

    private def self.callers_unknown(arg : String, error : IO) : Int32?
      error.puts "tartan callers: unknown option #{arg}"
    end
  end
end
