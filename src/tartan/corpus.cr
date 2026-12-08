require "./ir"
require "./diagnostics"
require "./certificate"
require "./frontends/crystal"
require "./frontends/ruby"

# Runs the soundness corpus.
#
# Every file under `corpus/crystal` declares its expected outcome on the first
# line as `# expect: <verdict>`.  The runner translates the file, proves each
# method through Lean, and compares the observed verdict with the declared one.
# A disagreement is a failure, and so is a file with a violation that Lean
# reports as proven.
module Tartan
  # Corpus runner (see `corpus/` and `CORPUS.md`).
  module Corpus
    extend self

    # One corpus file with its declared and observed outcome.
    struct Outcome
      getter name : String
      getter expected : String
      getter observed : String
      getter detail : String

      def initialize(@name : String, @expected : String, @observed : String, @detail : String = "")
      end

      # `unproven` accepts either a Lean refutation or an emitter refusal,
      # because both mean the obligation was not proved.
      def ok? : Bool
        return true if expected == "unproven" && (observed == "refuted" || observed == "refused")
        expected == observed
      end

      def to_s(io : IO) : Nil
        io << (ok? ? "ok   " : "FAIL ")
        io << name.ljust(26) << "expected=" << expected.ljust(9) << "observed=" << observed
        io << " (" << detail << ')' unless detail.empty?
      end
    end

    # Runs every `.cr` file in `dir`, in name order.
    def run(dir : String) : Array(Outcome)
      paths = Dir.glob(File.join(dir, "*.{cr,rb}"))
      paths.sort!
      paths.map { |path| run_file(path) }
    end

    def run_file(path : String) : Outcome
      name = File.basename(path)
      source = File.read(path)
      expected = expected_verdict(source)
      return Outcome.new(name, expected, "error", "no expected verdict declared") if expected.empty?
      frontend = path.ends_with?(".rb") ? Frontends::Ruby::Frontend : Frontends::Crystal::Frontend
      result = frontend.translate(source, path)
      return cutoff(name, expected, result) unless result.cutoffs.empty? && result.file_cutoffs.empty?
      return Outcome.new(name, expected, "cutoff", "no methods in scope") if result.methods.empty?
      generate(name, expected, result.methods)
    end

    private def cutoff(name : String, expected : String, result : Frontends::Syntax::Result) : Outcome
      reasons = (result.cutoffs + result.file_cutoffs).map(&.reason.to_token)
      Outcome.new(name, expected, "cutoff", reasons.join(", "))
    end

    private def generate(name : String, expected : String, methods : Array(IR::Method)) : Outcome
      lake = Process.find_executable("lake")
      return Outcome.new(name, expected, "error", "lake not found on PATH") unless lake
      proven = 0
      refuted = [] of String
      methods.each do |method|
        report = begin
          Diagnostics::Verifier.verify(method, lake)
        rescue ex : Backends::Lean4::Emitter::UnsupportedSubtyping
          return refusal(name, expected, method, ex)
        end
        case report.exit_code
        # Exit 2 is a limit, not a judgement: the verifier only reports a
        # rejection as a refutation when the obligation is provably false.
        when 2 then return Outcome.new(name, expected, "refused", report.to_text)
        when 1 then refuted << method.name
        else        proven += 1
        end
      end
      return Outcome.new(name, expected, "proven", "#{proven} proven") if refuted.empty?
      Outcome.new(name, expected, "unproven", "refuted: #{refuted.join(", ")}")
    end

    # A false obligation is a refutation; a pair the emitter cannot prove is a limit.
    private def refusal(name : String, expected : String, method : IR::Method, ex : Exception) : Outcome
      if Certificate.refutable?(method.body.static_type, method.return_type)
        return Outcome.new(name, expected, "refuted", "the inferred type is not below the declared type")
      end
      Outcome.new(name, expected, "refused", ex.message || "emitter limit")
    end

    private def expected_verdict(source : String) : String
      source.each_line do |line|
        match = line.match(/\A#\s*expect:\s*(\w+)/)
        return match[1] if match
      end
      ""
    end
  end
end
