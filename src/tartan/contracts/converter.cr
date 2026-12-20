require "../version"
require "../limits"
require "./declarations"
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

      # The converted signatures plus any constructs that could not be
      # represented.  `document` is still valid when diagnostics are present:
      # unsupported methods are omitted rather than widened to Top.
      struct Result
        getter source : String
        getter source_version : String
        getter signatures : Array(Declarations::Signature)
        getter diagnostics : Array(Diagnostic)

        def initialize(
          @source : String,
          @source_version : String,
          @signatures : Array(Declarations::Signature),
          @diagnostics : Array(Diagnostic),
        )
        end

        def success? : Bool
          @diagnostics.empty?
        end

        def document : String
          JSON.build do |json|
            json.object do
              json.field "schema_version", Declarations::SCHEMA_VERSION
              json.field "source", @source
              json.field "source_version", @source_version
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

      def convert_paths(paths : Array(String)) : Result
        files = collect_files(paths)
        signatures = [] of Declarations::Signature
        diagnostics = [] of Diagnostic
        kinds = [] of String
        files.each do |path|
          result = convert_file(path)
          kinds << result.source
          signatures.concat(result.signatures)
          diagnostics.concat(result.diagnostics)
        end
        Result.new(source_name(kinds), source_version, signatures, diagnostics)
      end

      def convert_source(source : String, path : String) : Result
        kind = source_kind(path)
        context = Context.new(path)
        begin
          parse_into(context, source, kind)
        rescue ex : Unsupported | Contracts::Error
          context.add_diagnostic(1, ex.message || "unsupported declaration source")
        end
        Result.new(kind, source_version, context.signatures, context.diagnostics)
      end

      private def convert_file(path : String) : Result
        source = read_file(path)
        convert_source(source, path)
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
