module Tartan
  module Diagnostics
    struct LeanResult
      getter output : String
      getter error : String
      getter? success : Bool
      getter exit_code : Int32

      def initialize(@output : String, @error : String, @success : Bool, @exit_code : Int32)
      end

      def combined : String
        "#{@output}\n#{@error}".strip
      end
    end

    # Runs `lake env lean` for a generated module.  Tests replace this with a
    # fake lake binary on PATH, so the compiler is never required in Crystal CI.
    module LeanRunner
      extend self

      # Only what a toolchain needs to start.  Everything else in the daemon's
      # environment (tokens, proxies, TARTAN_* overrides) stays out of a process
      # that compiles generated code, and a fixed locale keeps compiler messages
      # parseable.
      LEAN_ENV = {"LANG" => "C", "LC_ALL" => "C"}

      # Lean is a C++ process with a large heap.  The address-space cap is
      # applied through `prlimit` where the platform provides it, and the
      # limit is measured in mebibytes so it reads the same on every OS.
      DEFAULT_MEMORY_MB = 4096
      MEMORY_ENV        = "TARTAN_LEAN_MEMORY_MB"

      # nil means the platform or the user disabled the cap.
      def memory_limit_mb : Int32?
        raw = ENV[MEMORY_ENV]?
        return DEFAULT_MEMORY_MB unless raw
        value = raw.to_i?
        return DEFAULT_MEMORY_MB unless value
        return if value == 0
        value > 0 ? value : DEFAULT_MEMORY_MB
      end

      def run(lake : String, path : String, chdir : String, timeout : Time::Span? = nil) : LeanResult
        stdout_path = File.tempname("tartan-lean-out")
        stderr_path = File.tempname("tartan-lean-err")
        status = capture(lake, path, chdir, timeout, stdout_path, stderr_path)
        LeanResult.new(take(stdout_path), take(stderr_path), status.success?, status.exit_code? || 128 + status.system_exit_status.to_i32)
      end

      # Output goes to files rather than pipes.  A pipe stays open as long as any
      # process holds it, so a killed `lake` whose `lean` child survives would
      # keep the reader waiting instead of letting the deadline finish the run.
      private def capture(
        lake : String,
        path : String,
        chdir : String,
        timeout : Time::Span?,
        stdout_path : String,
        stderr_path : String,
      ) : Process::Status
        stdout_io = File.open(stdout_path, "w")
        stderr_io = File.open(stderr_path, "w")
        executable, arguments = command_for(lake, path)
        begin
          wait(Process.new(executable, arguments, output: stdout_io, error: stderr_io, chdir: chdir, clear_env: true, env: lean_env), timeout)
        ensure
          stdout_io.close
          stderr_io.close
        end
      end

      private def command_for(lake : String, path : String) : Tuple(String, Array(String))
        arguments = ["env", "lean", path]
        limit = memory_limit_mb
        return {lake, arguments} unless limit
        prlimit = Process.find_executable("prlimit")
        return {lake, arguments} unless prlimit
        {prlimit, ["--as=#{limit.to_i64 * 1024 * 1024}", "--", lake] + arguments}
      end

      private def lean_env : Hash(String, String)
        env = LEAN_ENV.dup
        {"PATH", "HOME", "TMPDIR", "ELAN_HOME"}.each do |name|
          value = ENV[name]?
          env[name] = value if value
        end
        env
      end

      private def take(path : String) : String
        File.exists?(path) ? File.read(path) : ""
      ensure
        File.delete?(path)
      end

      # A hung tactic must not hang the run, so the wait has a deadline and the
      # process is killed when it passes.
      private def wait(process : Process, timeout : Time::Span?) : Process::Status
        return process.wait unless timeout
        channel = Channel(Process::Status).new(1)
        spawn { channel.send(process.wait) }
        select
        when status = channel.receive
          status
        when timeout(timeout)
          # The waiter fiber is already inside `wait`, so this one must not call
          # it again: it would block forever on a process the other one reaps.
          process.signal(Signal::KILL)
          channel.receive
        end
      end
    end
  end
end
