require "digest/sha256"
require "json"
require "./ir"
require "./diagnostics/report"

module Tartan
  # A content-addressed store of verification results.  A method whose inputs
  # did not change does not need Lean again: the answer already exists, and the
  # key covers everything the answer depends on (ADR 0001's rule for the
  # certificate, without the parts a verdict does not read).
  #
  # The key is the method's canonical payload, the Lean toolchain the run would
  # use, and the digest of the formal core.  A contract, a signature or a core
  # lemma that changes changes the key, so a stale answer cannot be served.
  module Cache
    extend self

    # Bumped when the emitted module or the report shape changes, because the
    # key cannot see either from the method alone.
    SCHEMA = 1

    def enabled? : Bool
      value = ENV["TARTAN_NO_CACHE"]?
      value.nil? || value.empty?
    end

    def dir : String
      override = ENV["TARTAN_CACHE_DIR"]?
      return override if override
      base = ENV["XDG_CACHE_HOME"]? || File.join(Path.home.to_s, ".cache")
      File.join(base, "tartan", "proofs")
    end

    # Everything the emitted theorem depends on that the method payload does
    # not carry: the toolchain, the core modules, and this module's own version.
    def key(method : IR::Method, project_dir : String, lake : String) : String
      parts = [
        SCHEMA.to_s,
        IR::Serializer.method_id(method),
        toolchain(project_dir, lake),
        core_digest(project_dir),
      ]
      Digest::SHA256.hexdigest(parts.join('|'))
    end

    def fetch(key : String) : Diagnostics::Report?
      path = path_for(key)
      return unless File.exists?(path)
      parse(File.read(path))
    rescue JSON::ParseException | KeyError | TypeCastError
      # A truncated or unreadable entry is a miss, not an error: the run can
      # always ask Lean again.
      nil
    end

    def store(key : String, report : Diagnostics::Report) : Nil
      path = path_for(key)
      Dir.mkdir_p(File.dirname(path))
      File.write(path, report.to_json)
    rescue IO::Error
      # A cache that cannot be written is a slower run, never a failed one.
      nil
    end

    private def path_for(key : String) : String
      File.join(dir, key[0, 2], "#{key}.json")
    end

    # The toolchain is identified by the pin and the resolved package set, both
    # of which are files: asking lean itself for its version would cost the very
    # startup the cache exists to avoid.
    private def toolchain(project_dir : String, lake : String) : String
      pin = ["lean/lean-toolchain", "lean-toolchain"].compact_map { |path| read(File.join(project_dir, path)) }
      manifest = read(File.join(project_dir, "lean", "lake-manifest.json"))
      binary = File.info?(lake).try { |info| "#{info.size}:#{info.modification_time.to_unix}" }
      Digest::SHA256.hexdigest([pin.join('\n'), manifest || "", binary || lake].join('|'))
    end

    # The core modules are the trusted base: if a lemma changes, every proof
    # that used it has to be checked again.
    def core_digest(project_dir : String) : String
      @@core_digest ||= {} of String => String
      @@core_digest[project_dir] ||= compute_core_digest(project_dir)
    end

    @@core_digest = {} of String => String

    private def compute_core_digest(project_dir : String) : String
      root = File.join(project_dir, "lean", "Tartan")
      return "none" unless Dir.exists?(root)
      digest = Digest::SHA256.new
      Dir.glob(File.join(root, "**", "*.lean")).sort.each do |path|
        digest.update(path.sub(root, ""))
        digest.update(File.read(path))
      end
      digest.final.hexstring
    end

    private def read(path : String) : String?
      File.read(path) if File.exists?(path)
    end

    private def parse(text : String) : Diagnostics::Report?
      object = JSON.parse(text)
      hypotheses = object["hypotheses"].as_a.map { |item| hypothesis(item) }
      diagnostics = object["diagnostics"].as_a.map { |item| diagnostic(item) }
      verdict = Diagnostics::Verdict.from_token(object["verdict"].as_s)
      Diagnostics::Report.new(diagnostics, hypotheses, verdict)
    end

    private def hypothesis(item : JSON::Any) : IR::Hypothesis
      IR::Hypothesis.new(
        item["provider"].as_s,
        item["symbol"].as_s,
        item["contract"].as_s,
        item["lean_prop"].as_s,
      )
    end

    private def diagnostic(item : JSON::Any) : Diagnostics::Diagnostic
      Diagnostics::Diagnostic.new(
        item["code"].as_s,
        item["severity"].as_s,
        item["message"].as_s,
        item["file"]?.try(&.as_s?),
        item["line"]?.try(&.as_i?),
        item["column"]?.try(&.as_i?),
        item["goal"]?.try(&.as_s?),
        item["trace"]?.try(&.as_a?).try(&.map(&.as_s)) || [] of String,
      )
    end
  end
end
