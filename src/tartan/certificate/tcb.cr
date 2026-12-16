require "digest/sha256"
require "../contracts"

module Tartan
  module Certificate
    class Error < Exception
    end

    # The part of the trust base a certificate pins down: which TARTAN version
    # produced it, which Lean checked it, and the digests of the Lean core and
    # the contract set it was derived from (ADR 0001).
    struct Tcb
      # Files whose content defines the Lean core. Tests are hashed out on
      # purpose: editing a test must not invalidate a valid certificate.
      CORE_FILES = [
        "lean/Tartan.lean",
        "lean/lean-toolchain",
      ]

      getter tartan_version : String
      getter frontend_adapter : String
      getter lean_toolchain : String
      getter lean_commit : String
      getter core_sha256 : String
      getter contracts_sha256 : String

      def initialize(
        @tartan_version : String,
        @frontend_adapter : String,
        @lean_toolchain : String,
        @lean_commit : String,
        @core_sha256 : String,
        @contracts_sha256 : String,
      )
      end

      def self.current(
        root : String = ".",
        adapter : String = "crystal",
        lean_version : String? = nil,
      ) : Tcb
        new(
          Tartan::VERSION,
          adapter,
          toolchain(root),
          lean_commit(lean_version),
          core_sha256(root),
          contracts_sha256(root, adapter),
        )
      end

      # The digest of the contract table for this language under `root`.
      # Naming a language the tool does not have would record a digest for a
      # table nothing used, so an unknown adapter takes the default one.
      def self.contracts_sha256(root : String, adapter : String) : String
        language = adapter == "ruby" ? "ruby" : "crystal"
        Contracts::Loader.load(File.join(root, Contracts::Loader.filename(language))).contracts_sha256
      end

      # `path\0content` per file, over the lexicographically sorted list of
      # core modules plus the root module and the toolchain pin.
      def self.core_sha256(root : String) : String
        files = Dir.glob(File.join(root, "lean/Tartan/**/*.lean"))
          .reject(&.includes?("/Tests/"))
          .map { |path| relative(path, root) }
        files.concat CORE_FILES
        files.sort!
        path = files.find { |name| !File.exists?(File.join(root, name)) }
        raise Error.new("core file not found: #{path}") if path
        digest = Digest::SHA256.new
        files.each do |name|
          digest.update("#{name}\0")
          digest.update(File.read(File.join(root, name)))
        end
        digest.final.hexstring
      end

      def self.toolchain(root : String) : String
        path = File.join(root, "lean/lean-toolchain")
        return "unknown" unless File.exists?(path)
        File.read(path).strip
      end

      # Lean prints `Lean (version 4.36.0, arm64-apple-darwin, commit 48b9b70, Release)`.
      def self.lean_commit(version_output : String?) : String
        return "unknown" unless version_output
        match = version_output.match(/commit ([0-9a-f]+)/)
        match ? match[1] : "unknown"
      end

      private def self.relative(path : String, root : String) : String
        prefix = root == "." ? "./" : "#{root}/"
        path.starts_with?(prefix) ? path[prefix.size..] : path
      end
    end
  end
end
