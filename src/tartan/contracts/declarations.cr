require "digest/sha256"
require "json"

require "../ir"
require "../limits"
require "./entry"
require "./loader"

module Tartan
  module Contracts
    # Declared method signatures, imported from an external type checker.
    #
    # TARTAN does not parse RBS or Sorbet.  A producer outside this repository
    # turns those files into this document, and the frontend uses it as the
    # declared type of a method.  Without it a language with no annotations has
    # nothing to prove against: the goal would be the type inferred from the
    # body, which is true by construction and finds nothing.
    module Declarations
      extend self

      SCHEMA_VERSION = 1

      # Parameter kinds a local can be bound from.
      BINDABLE_KINDS = [Kind::Required, Kind::Optional, Kind::Keyword]

      # A parameter as the producer saw it.  `required`, `optional` and
      # `keyword` parameters are bindable: a default value is evaluated at call
      # time, so inside the body the parameter already has its declared type,
      # and a keyword parameter is passed by name rather than by position.  A
      # `rest`, `keyword_rest` or explicit `block` parameter changes the
      # calling convention the IR does not model, so a signature that carries
      # one makes the method a cutoff rather than a guess.
      enum Kind
        Required
        Optional
        Rest
        Keyword
        KeywordRest
        Block

        def self.from_token(token : String) : Kind
          case token
          when "required"     then Required
          when "optional"     then Optional
          when "rest"         then Rest
          when "keyword"      then Keyword
          when "keyword_rest" then KeywordRest
          when "block"        then Block
          else                     raise Error.new("unknown parameter kind #{token.inspect}")
          end
        end

        def to_token : String
          case self
          in Required    then "required"
          in Optional    then "optional"
          in Rest        then "rest"
          in Keyword     then "keyword"
          in KeywordRest then "keyword_rest"
          in Block       then "block"
          end
        end
      end

      # One declared parameter.
      struct Parameter
        getter name : String
        getter type : IR::Type
        getter kind : Kind

        def initialize(@name : String, @type : IR::Type, @kind : Kind)
        end

        def canonical_json : String
          %({"name":#{name.inspect},"type":#{type.to_lean.inspect},"kind":#{kind.to_token.inspect}})
        end
      end

      # One declared method.
      struct Signature
        getter owner : String?
        getter method : String
        getter? class_method : Bool
        getter params : Array(Parameter)
        getter return_type : IR::Type
        # The method's block clause, when it has one: a procedure type for a
        # required block or a union with nil for an optional block.
        getter block : IR::Type?

        def initialize(
          @owner : String?,
          @method : String,
          @class_method : Bool,
          @params : Array(Parameter),
          @return_type : IR::Type,
          @block : IR::Type? = nil,
        )
        end

        # The symbol the IR uses: `A#b` for an instance method, `A.b` for one
        # defined on the singleton.
        def symbol : String
          return method unless owner
          class_method? ? "#{owner}.#{method}" : "#{owner}##{method}"
        end

        # Whether every parameter can be bound to a local.  A rest, keyword-rest
        # or explicit block parameter describes a call the frontends cannot
        # translate, so the method becomes a cutoff.
        def bindable? : Bool
          params.all? { |param| BINDABLE_KINDS.includes?(param.kind) }
        end

        def canonical_json : String
          String.build do |io|
            io << %({"owner":) << (owner ? owner.inspect : "null")
            io << %(,"method":) << method.inspect
            io << %(,"class_method":) << class_method?
            io << %(,"params":[)
            params.each_with_index do |param, index|
              io << ", " if index.positive?
              io << param.canonical_json
            end
            io << %(],"return_type":) << return_type.to_lean.inspect
            if block = @block
              io << %(,"block":) << block.to_lean.inspect
            end
            io << '}'
          end
        end
      end

      # One raw source file behind an external declarations document.
      struct SourceFile
        getter path : String
        getter sha256 : String

        def initialize(@path : String, @sha256 : String)
        end

        def to_json(json : JSON::Builder) : Nil
          json.object do
            json.field "path", @path
            json.field "sha256", @sha256
          end
        end
      end

      # Provenance of signatures that came from a gem's RBS collection.
      struct External
        getter gem : String
        getter version : String
        getter files : Array(SourceFile)
        getter digest : String

        def initialize(@gem : String, @version : String, @files : Array(SourceFile), @digest : String)
        end

        def to_json(json : JSON::Builder) : Nil
          json.object do
            json.field "gem", @gem
            json.field "version", @version
            json.field "files" do
              json.array do
                @files.each(&.to_json(json))
              end
            end
            json.field "digest", @digest
          end
        end
      end

      # What one source file did with the declarations document.  `unused` is
      # the whole document's leftover count; the lists are the part that names
      # this file's own types, so a per-file warning is about this file.
      struct Usage
        getter unused : Int32
        getter missing : Array(String)
        getter declined : Array(String)

        def initialize(
          @unused : Int32,
          @missing : Array(String) = [] of String,
          @declined : Array(String) = [] of String,
        )
        end

        def to_json(json : JSON::Builder) : Nil
          json.object do
            json.field "unused", @unused
            json.field "missing" do
              json.array do
                @missing.each { |symbol| json.string(symbol) }
              end
            end
            json.field "declined" do
              json.array do
                @declined.each { |symbol| json.string(symbol) }
              end
            end
          end
        end
      end

      # A declaration set loaded from one document.
      class Set
        getter source : String
        getter source_version : String
        getter signatures : Array(Signature)
        getter external : External?
        getter rejected : Array(String)
        property? trusted : Bool

        def initialize(
          @source : String,
          @source_version : String,
          @signatures : Array(Signature),
          @external : External? = nil,
          @rejected : Array(String) = [] of String,
          @trusted : Bool = false,
        )
        end

        def external? : Bool
          !@external.nil?
        end

        # `verified` when an external document was allowlisted or explicitly
        # trusted; otherwise its signatures remain explicit assumptions.
        def trust_status : String
          external? && !trusted? ? "assumed" : "verified"
        end

        def lookup(owner : String?, method : String, class_method : Bool) : Signature?
          owners = owner.nil? ? ["Object", nil] : [owner]
          owners.each do |candidate|
            found = @signatures.find do |signature|
              signature.owner == candidate && signature.method == method && signature.class_method? == class_method
            end
            return found if found
          end
          nil
        end

        # Digest over the canonically sorted set, so the document may list
        # signatures in any order and still identify the same claims.
        def digest : String
          Declarations.digest_for(@signatures)
        end

        def size : Int32
          @signatures.size
        end
      end

      # One signature as it appears in JSON.
      private struct RawSignature
        include JSON::Serializable

        getter owner : String?
        getter method : String
        getter? class_method : Bool = false
        getter params : Array(RawParameter)
        getter return_type : String
        getter block : String? = nil
      end

      private struct RawParameter
        include JSON::Serializable

        getter name : String
        getter type : String
        getter kind : String = "required"
      end

      struct RawExternal
        include JSON::Serializable

        getter gem : String
        getter version : String
        getter files : Array(RawSourceFile)
        getter digest : String?
      end

      struct RawSourceFile
        include JSON::Serializable

        getter path : String
        getter sha256 : String
      end

      private struct Document
        include JSON::Serializable

        getter schema_version : Int32
        getter source : String = "unknown"
        getter source_version : String = "unknown"
        getter methods : Array(RawSignature)
        getter external : RawExternal?
        getter rejected : Array(String) = [] of String
      end

      def load(path : String) : Set
        if limit = Limits.max_import_bytes
          size = File.size(path)
          if size > limit
            raise Error.new("declarations #{path} is #{size} bytes, limit is #{limit} (#{Limits::MAX_IMPORT_BYTES_ENV})")
          end
        end
        from_json(File.read(path))
      rescue ex : File::Error
        raise Error.new("cannot read declarations #{path}: #{ex.message}")
      end

      def from_json(text : String) : Set
        if limit = Limits.max_import_bytes
          if text.bytesize.to_i64 > limit
            raise Error.new("declarations document is #{text.bytesize} bytes, limit is #{limit} (#{Limits::MAX_IMPORT_BYTES_ENV})")
          end
        end
        document = Document.from_json(text)
        unless document.schema_version == SCHEMA_VERSION
          raise Error.new("unsupported declarations schema #{document.schema_version}")
        end
        if (limit = Limits.max_import_entries) && document.methods.size.to_i64 > limit
          raise Error.new("declarations document has #{document.methods.size} methods, limit is #{limit} (#{Limits::MAX_IMPORT_ENTRIES_ENV})")
        end
        rejected = validate_rejected(document.rejected)
        signatures = deduplicate(document.methods.map { |raw| signature(raw) })
        signatures.reject! { |signature| rejected.includes?(signature.symbol) }
        external = parse_external(document.external, signatures)
        Set.new(document.source, document.source_version, signatures, external, rejected)
      rescue ex : JSON::ParseException
        raise Error.new("cannot parse declarations: #{ex.message}")
      end

      private def validate_rejected(symbols : Array(String)) : Array(String)
        symbols.each do |symbol|
          raise Error.new("rejected declaration symbol must not be empty") if symbol.empty?
        end
        symbols.uniq.sort!
      end

      private def parse_external(raw : RawExternal?, signatures : Array(Signature)) : External?
        return unless raw
        raise Error.new("external gem name must not be empty") if raw.gem.empty?
        raise Error.new("external gem version must not be empty") if raw.version.empty?
        raise Error.new("external gem provenance needs at least one source file") if raw.files.empty?
        files = raw.files.map do |file|
          raise Error.new("external source path must not be empty") if file.path.empty?
          unless file.sha256.matches?(/\A[0-9a-f]{64}\z/)
            raise Error.new("external source #{file.path} needs a lowercase sha256 digest")
          end
          SourceFile.new(file.path, file.sha256)
        end
        digest = raw.digest || digest_for(signatures)
        unless digest.matches?(/\A[0-9a-f]{64}\z/)
          raise Error.new("external signature digest must be a lowercase sha256")
        end
        External.new(raw.gem, raw.version, files, digest)
      end

      # Canonical digest over a signature list, exposed so converters can pin
      # the external declarations document they produced.
      def digest_for(signatures : Array(Signature)) : String
        rendered = signatures.map(&.canonical_json)
        rendered.sort!
        Digest::SHA256.hexdigest(rendered.join('\n'))
      end

      private def signature(raw : RawSignature) : Signature
        validate_signature(raw)
        params = raw.params.map do |param|
          Parameter.new(param.name, TypeParser.parse(param.type), Kind.from_token(param.kind))
        end
        block = raw.block.try do |text|
          raise Error.new("declaration #{raw.method.inspect} has an empty block type") if text.strip.empty?
          TypeParser.parse(text)
        end
        Signature.new(raw.owner, raw.method, raw.class_method?, params, TypeParser.parse(raw.return_type), block)
      end

      private def validate_signature(raw : RawSignature) : Nil
        raise Error.new("declaration method must not be empty") if raw.method.empty?
        if owner = raw.owner
          raise Error.new("declaration owner must not be empty") if owner.empty?
        end
        if raw.return_type.strip.empty?
          raise Error.new("declaration #{raw.method.inspect} has an empty return type")
        end
        names = ::Set(String).new
        raw.params.each do |param|
          raise Error.new("declaration #{raw.method.inspect} has a parameter with an empty name") if param.name.empty?
          raise Error.new("declaration #{raw.method.inspect} has an empty parameter type") if param.type.strip.empty?
          raise Error.new("declaration #{raw.method.inspect} repeats parameter #{param.name.inspect}") if names.includes?(param.name)
          names << param.name
        end
      end

      private def deduplicate(signatures : Array(Signature)) : Array(Signature)
        by_symbol = {} of String => Signature
        result = [] of Signature
        signatures.each do |signature|
          existing = by_symbol[signature.symbol]?
          if existing
            next if existing.canonical_json == signature.canonical_json
            raise Error.new("conflicting declaration for #{signature.symbol}")
          end
          by_symbol[signature.symbol] = signature
          result << signature
        end
        result
      end
    end
  end
end
