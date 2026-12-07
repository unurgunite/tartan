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

      def run(lake : String, path : String, chdir : String) : LeanResult
        output = IO::Memory.new
        error = IO::Memory.new
        status = Process.run(lake, ["env", "lean", path], output: output, error: error, chdir: chdir)
        LeanResult.new(output.to_s, error.to_s, status.success?, status.exit_code)
      end
    end
  end
end
