require "digest/sha256"
require "../version"
require "../limits"
require "./declarations"
require "./converter/rbs_symbols"
require "./converter/context"
require "./converter/type_text"
require "./converter/type_reader"
require "./converter/rbs_parser"
require "./converter/rbi_parser"

module Tartan
  module Contracts
    # Converts RBS and Sorbet RBI signatures into the schema_version 1
    # declarations document that `tartan verify --declarations` reads.
    module Converter
      extend self

      # One input file and the digest of the bytes that produced the
      # declarations.  The digest is over the raw source, not the parsed
      # signatures, so a whitespace or comment edit is visible to a reviewer.
      record SourceFile, path : String, sha256 : String, kind : String

      # The converted signatures plus any constructs that could not be
      # represented.  `document` is still valid when diagnostics are present:
      # unsupported methods are omitted rather than widened to Top.
      struct Result
        getter source : String
        getter source_version : String
        getter signatures : Array(Declarations::Signature)
        getter diagnostics : Array(Diagnostic)
        getter sources : Array(SourceFile)
        getter external : Declarations::External?

        def initialize(
          @source : String,
          @source_version : String,
          signatures : Array(Declarations::Signature),
          @diagnostics : Array(Diagnostic),
          @sources : Array(SourceFile) = [] of SourceFile,
          @external : Declarations::External? = nil,
        )
          @signatures = signatures.sort_by do |signature|
            {signature.symbol, signature.class_method? ? 1 : 0, signature.canonical_json}
          end
        end

        def success? : Bool
          @diagnostics.empty?
        end

        # Digest over the canonical signatures, independent of input order.
        def canonical_digest : String
          Declarations::Set.new(@source, @source_version, @signatures).digest
        end

        # The provenance sidecar: what the converter read, the version that read
        # it, and the digest of the canonical document it produced.
        def manifest : String
          JSON.build do |json|
            json.object do
              json.field "schema_version", Declarations::SCHEMA_VERSION
              json.field "converter_version", @source_version
              json.field "source", @source
              json.field "canonical_digest", canonical_digest
              json.field "signature_count", @signatures.size
              json.field "sources" do
                json.array do
                  @sources.each do |source|
                    json.object do
                      json.field "path", source.path
                      json.field "kind", source.kind
                      json.field "sha256", source.sha256
                    end
                  end
                end
              end
            end
          end
        end

        def document : String
          JSON.build do |json|
            json.object do
              json.field "schema_version", Declarations::SCHEMA_VERSION
              json.field "source", @source
              json.field "source_version", @source_version
              if external = @external
                json.field "external" do
                  external.to_json(json)
                end
              end
              json.field "methods" do
                json.array do
                  @signatures.each { |signature| write_signature(json, signature) }
                end
              end
            end
          end
        end

        private def write_signature(json : JSON::Builder, signature : Declarations::Signature) : Nil
          json.object do
            write_owner(json, signature.owner)
            json.field "method", signature.method
            json.field "class_method", signature.class_method?
            json.field "params" do
              json.array do
                signature.params.each { |param| write_param(json, param) }
              end
            end
            json.field "return_type", TypeText.render(signature.return_type)
            if block = signature.block
              json.field "block", TypeText.render(block)
            end
          end
        end

        private def write_owner(json : JSON::Builder, owner : String?) : Nil
          if owner
            json.field "owner", owner
          else
            json.field "owner", nil
          end
        end

        private def write_param(json : JSON::Builder, param : Declarations::Parameter) : Nil
          json.object do
            json.field "name", param.name
            json.field "type", TypeText.render(param.type)
            json.field "kind", param.kind.to_token
          end
        end
      end

      def convert_paths(paths : Array(String), gem : String? = nil, gem_version : String? = nil) : Result
        if gem.nil? != gem_version.nil?
          raise Contracts::Error.new("--gem and --gem-version must be supplied together")
        end
        files = collect_files(paths)
        sources = files.map { |path| {path, read_file(path)} }
        symbols = build_symbols(sources)
        merged = Merged.new
        sources.each do |entry|
          path, source = entry
          merged.add(path, convert_source(source, path, symbols))
        end
        external = gem && gem_version ? external_provenance(gem, gem_version, merged.sources, merged.signatures) : nil
        Result.new(source_name(merged.kinds), source_version, merged.signatures, merged.diagnostics, merged.sources, external)
      end

      private def external_provenance(
        gem : String,
        version : String,
        sources : Array(SourceFile),
        signatures : Array(Declarations::Signature),
      ) : Declarations::External
        raise Contracts::Error.new("--gem must not be empty") if gem.empty?
        raise Contracts::Error.new("--gem-version must not be empty") if version.empty?
        files = sources.map { |source| Declarations::SourceFile.new(source.path, source.sha256) }
        Declarations::External.new(gem, version, files, Declarations.digest_for(signatures))
      end

      # Cross-file merge state: reopened owners contribute once, identical
      # signatures collapse, and a conflicting signature is diagnosed instead
      # of the last file silently winning.
      private class Merged
        getter signatures = [] of Declarations::Signature
        getter diagnostics = [] of Diagnostic
        getter sources = [] of SourceFile
        getter kinds = [] of String

        def initialize
          @by_symbol = {} of String => Declarations::Signature
        end

        def add(path : String, result : Result) : Nil
          @kinds << result.source
          @sources << SourceFile.new(path, result.sources.first.sha256, result.source)
          result.signatures.each { |signature| merge(path, signature) }
          @diagnostics.concat(result.diagnostics)
        end

        private def merge(path : String, signature : Declarations::Signature) : Nil
          existing = @by_symbol[signature.symbol]?
          if existing
            return if existing.canonical_json == signature.canonical_json
            @diagnostics << Diagnostic.new(path, 1, "conflicting declaration for #{signature.symbol}")
          else
            @by_symbol[signature.symbol] = signature
            @signatures << signature
          end
        end
      end

      # Every RBS file contributes its aliases, interfaces and owners before
      # any signature is read, so a type named by an alias in one file is
      # resolved in another.
      private def build_symbols(sources : Array(Tuple(String, String))) : RbsSymbols
        symbols = RbsSymbols.new
        sources.each do |entry|
          path, source = entry
          symbols.merge!(RbsSymbols.scan(source)) if source_kind(path) == "rbs"
        end
        symbols
      end

      def convert_source(source : String, path : String, symbols : RbsSymbols? = nil) : Result
        kind = source_kind(path)
        symbols ||= kind == "rbs" ? RbsSymbols.scan(source) : RbsSymbols.new
        context = Context.new(path, symbols)
        if docscribe_generated?(source)
          context.add_diagnostic(1, "RBS generated by docscribe is not a proof input; review the signatures by hand")
        else
          begin
            parse_into(context, source, kind)
          rescue ex : Unsupported | Contracts::Error
            context.add_diagnostic(1, ex.message || "unsupported declaration source")
          end
        end
        sources = [SourceFile.new(path, Digest::SHA256.hexdigest(source), kind)]
        Result.new(kind, source_version, context.signatures, context.diagnostics, sources)
      end

      # Docscribe writes RBS from YARD heuristics.  Feeding that back into the
      # declaration loader would close a loop in which a guess becomes proof.
      private def docscribe_generated?(source : String) : Bool
        source.lines.first(10).any? do |line|
          line.includes?("Generated by docscribe-tartan") || line.includes?("TARTAN verified:") ||
            line.includes?("TARTAN unverified:")
        end
      end

      private def parse_into(context : Context, source : String, kind : String) : Nil
        if kind == "rbs"
          RbsParser.new(context).parse(source)
        else
          RbiParser.new(context).parse(source)
        end
      end

      private def source_kind(path : String) : String
        ext = File.extname(path).downcase
        case ext
        when ".rbs" then "rbs"
        when ".rbi" then "sorbet"
        else             raise Contracts::Error.new("unsupported declaration file #{path}: expected .rbs or .rbi")
        end
      end

      private def collect_files(paths : Array(String)) : Array(String)
        files = [] of String
        paths.each do |path|
          if File.directory?(path)
            files.concat(Dir.glob(File.join(path, "**", "*.rbs")))
            files.concat(Dir.glob(File.join(path, "**", "*.rbi")))
          elsif File.file?(path)
            source_kind(path)
            files << path
          else
            raise Contracts::Error.new("no such declaration path: #{path}")
          end
        end
        files.sort.uniq!
        files
      end

      private def read_file(path : String) : String
        if limit = Limits.max_import_bytes
          size = File.size(path)
          if size > limit
            raise Contracts::Error.new("declaration source #{path} is #{size} bytes, limit is #{limit} (#{Limits::MAX_IMPORT_BYTES_ENV})")
          end
        end
        File.read(path)
      rescue ex : File::Error
        raise Contracts::Error.new("cannot read declaration source #{path}: #{ex.message}")
      end

      private def source_name(kinds : Array(String)) : String
        unique = kinds.uniq.sort!
        return "rbs" if unique.empty?
        unique.join("+")
      end

      private def source_version : String
        "tartan #{Tartan::VERSION}"
      end
    end
  end
end
