require "./ir"
require "./backends/lean4/emitter"

module Tartan
  module CLI
    EXIT_OK      = 0
    EXIT_REFUTED = 1
    EXIT_ERROR   = 2

    USAGE = <<-TEXT
      Usage: tartan <command> [options]

      Commands:
        verify   Verify type obligations (not implemented)
        ir       Print the normalized IR (not implemented)
        lean     Emit a Lean module from method JSON
        server   Start the JSON-RPC server (not implemented)
        cache    Manage the proof cache (not implemented)
        doctor   Check local toolchain
        --version, -v
        --help, -h

      Exit codes:
        0  Success
        1  Type soundness violation
        2  Execution, parse, or toolchain error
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

    # Parsed options for the `lean` command.
    class LeanOptions
      property input : String?
      property output : String?
      property? check = false
    end

    def self.run(argv : Array(String), output : IO = STDOUT, error : IO = STDERR) : Int32
      case argv.first?
      when nil
        error.print USAGE
        EXIT_ERROR
      when "--help", "-h", "help"
        output.print USAGE
        EXIT_OK
      when "--version", "-v"
        output.puts "tartan #{Tartan::VERSION}"
        EXIT_OK
      when "doctor"
        doctor(output)
      when "lean"
        lean(argv[1..], output, error)
      when "verify", "ir", "server", "cache"
        not_implemented(argv.first, error)
      else
        unknown_command(argv.first, error)
      end
    end

    private def self.lean(args : Array(String), output : IO, error : IO) : Int32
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
      run_lean(options, output, error)
    end

    private def self.parse_lean_positional(arg : String, options : LeanOptions, error : IO) : Int32?
      return lean_error(error, "unknown option #{arg}") if arg.starts_with?('-') && arg != "-"
      return lean_error(error, "expected one input path") if options.input
      options.input = arg
      nil
    end

    private def self.run_lean(options : LeanOptions, output : IO, error : IO) : Int32
      input = options.input
      return lean_error(error, "missing input path") unless input
      payload = input == "-" ? STDIN.gets_to_end : File.read(input)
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
