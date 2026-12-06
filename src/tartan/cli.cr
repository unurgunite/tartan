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
        lean     Emit a Lean module (not implemented)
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
      when "verify", "ir", "lean", "server", "cache"
        error.puts "tartan #{argv.first} is not implemented in v#{Tartan::VERSION}."
        EXIT_ERROR
      else
        error.puts "Unknown command: #{argv.first}"
        error.puts
        error.print USAGE
        EXIT_ERROR
      end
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
