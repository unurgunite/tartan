require "file_utils"
require "./manifest"

module Tartan
  module Certificate
    # The three files that make up a certificate. Keeping the set to a
    # manifest, the canonical IR and the compiled module is deliberate: a
    # reader needs nothing else to reproduce the result (ADR 0001).
    class Bundle
      IR_FILE     = "ir.json"
      MANIFEST    = "manifest.json"
      MODULE_FILE = "Module.lean"

      getter manifest : Manifest
      getter ir_json : String
      getter lean : String

      def initialize(@manifest : Manifest, @ir_json : String, @lean : String)
      end

      def cert_id : String
        @manifest.cert_id
      end

      # File name to contents, in the order they are written.
      def files : Array(Tuple(String, String))
        [
          {MANIFEST, @manifest.to_json},
          {IR_FILE, @ir_json},
          {MODULE_FILE, @lean},
        ]
      end
    end

    # Where bundles live. The default is the XDG cache, because a certificate
    # is a cache entry and a store of evidence at the same time: the cache key
    # is the certificate id.
    module Store
      extend self

      def default_root : String
        base = ENV["XDG_CACHE_HOME"]? || File.join(Path.home.to_s, ".cache")
        File.join(base, "tartan", "certs")
      end

      def write(bundle : Bundle, root : String = default_root) : String
        dir = File.join(root, bundle.cert_id)
        Dir.mkdir_p(dir)
        File.chmod(root, File::Permissions.new(0o700))
        File.chmod(dir, File::Permissions.new(0o700))
        bundle.files.each { |name, content| File.write(File.join(dir, name), content) }
        dir
      end
    end
  end
end
