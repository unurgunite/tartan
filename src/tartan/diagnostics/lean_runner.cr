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

      def run(lake : String, path : String, chdir : String, timeout : Time::Span? = nil) : LeanResult
        output = IO::Memory.new
        error = IO::Memory.new
        process = Process.new(lake, ["env", "lean", path], output: output, error: error, chdir: chdir)
        status = wait(process, timeout)
        LeanResult.new(output.to_s, error.to_s, status.success?, status.exit_code)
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
          process.signal(Signal::KILL)
          process.wait
        end
      end
    end
  end
end
