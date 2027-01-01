require "./entry"
require "../limits"

module Tartan
  module Contracts
    # Parses the small type language used by contract and declaration files.
    #
    # The language covers what a stdlib contract or an imported signature needs
    # and nothing more: the primitive names, unions joined with `|`, a nilable
    # suffix, generics written with parentheses, and tuples.  Two names carry a
    # weaker claim than they look like they do, and say so here rather than in a
    # comment at the call site: `untyped` and `void` become `Top`, because they
    # promise nothing the body must satisfy, while `self` keeps a marker that
    # translation resolves to the enclosing class.
    #
    # A name the language does not know becomes a nominal type, which is right
    # for a class name and wrong for a typo.  Nothing here can tell the two
    # apart, so a misspelled primitive surfaces as a nominal rather than an
    # error; `tartan ir` printing the type is how it gets caught.
    module TypeParser
      extend self

      PRIMITIVES = {
        "Int"     => IR::Type::IntTy.new,
        "Integer" => IR::Type::IntTy.new,
        "Float"   => IR::Type::FloatTy.new,
        "String"  => IR::Type::StringTy.new,
        "Bool"    => IR::Type::BoolTy.new,
        "bool"    => IR::Type::BoolTy.new,
        "Boolean" => IR::Type::BoolTy.new,
        "Symbol"  => IR::Type::SymbolTy.new,
        "Nil"     => IR::Type::NilTy.new,
        "nil"     => IR::Type::NilTy.new,
        "untyped" => IR::Type::Top.new,
        "void"    => IR::Type::Top.new,
        "top"     => IR::Type::Top.new,
        "Top"     => IR::Type::Top.new,
        "bot"     => IR::Type::Bot.new,
        "Bot"     => IR::Type::Bot.new,
        "self"    => IR::Type::SelfTy.new,
      }

      NILABLE = '?'
      TUPLE   = "Tuple("
      NAME    = /\A[A-Za-z_][A-Za-z0-9_]*(?:::[A-Za-z_][A-Za-z0-9_]*)*\z/

      def parse(text : String) : IR::Type
        stripped = text.strip
        raise Error.new("empty type") if stripped.empty?
        parse_text(stripped, 0)
      end

      private def parse_text(text : String, depth : Int32) : IR::Type
        text = text.strip
        raise Error.new("empty type") if text.empty?
        check_balanced(text)
        members = split_union(text)
        return parse_atom(members.first, depth) if members.size == 1
        raise Error.new("empty union member in #{text}") if members.any?(&.empty?)
        IR::Type::Union.new(members.map { |member| parse_atom(member, depth) }).normalize
      end

      private def check_balanced(text : String) : Nil
        depth = 0
        text.each_char do |char|
          depth += 1 if char == '('
          depth -= 1 if char == ')'
          raise Error.new("unbalanced parentheses in type #{text}") if depth.negative?
        end
        raise Error.new("unbalanced parentheses in type #{text}") unless depth.zero?
      end

      private def split_union(text : String) : Array(String)
        split_list(text, '|')
      end

      # Splits on a separator that only counts at the top level, so a generic
      # argument list or a nested tuple stays one member.
      private def split_list(text : String, separator : Char) : Array(String)
        parts = [] of String
        depth = 0
        current = String::Builder.new
        text.each_char do |char|
          depth += 1 if char == '('
          depth -= 1 if char == ')'
          if char == separator && depth.zero?
            parts << current.to_s.strip
            current = String::Builder.new
          else
            current << char
          end
        end
        parts << current.to_s.strip
        parts
      end

      private def parse_atom(text : String, depth : Int32) : IR::Type
        check_depth(depth)
        text = text.strip
        raise Error.new("empty type") if text.empty?
        return PRIMITIVES[text] if PRIMITIVES.has_key?(text)
        return nilable(text, depth) if text.ends_with?(NILABLE)
        return tuple(text, depth) if text.starts_with?(TUPLE)
        if open = generic_open(text)
          return generic(text, open, depth)
        end
        raise Error.new("malformed type #{text}") if text.includes?('(') || text.includes?(')')
        raise Error.new("malformed type #{text}") unless NAME.matches?(text)
        IR::Type::Nominal.new(text)
      end

      private def generic(text : String, open : Int32, depth : Int32) : IR::Type
        name = text[0, open]
        raise Error.new("missing type name in #{text}") unless NAME.matches?(name)
        inner = text[(open + 1)..-2]
        raise Error.new("empty type arguments in #{text}") if inner.strip.empty?
        args = split_list(inner, ',').map do |arg|
          raise Error.new("empty type argument in #{text}") if arg.empty?
          parse_text(arg, depth + 1)
        end
        return IR::Type::Proc.new(args[0, args.size - 1], args.last) if name == "Proc" && !args.empty?
        IR::Type::Nominal.new(name, args)
      end

      # The first parenthesis must close on the last character; anything else
      # is a malformed generic rather than a nested type.
      private def generic_open(text : String) : Int32?
        open = text.index('(')
        return unless open && text.ends_with?(')')
        depth = 0
        text.each_char_with_index do |char, index|
          next if index < open
          depth += 1 if char == '('
          depth -= 1 if char == ')'
          return if depth.zero? && index != text.size - 1
        end
        open
      end

      private def nilable(text : String, depth : Int32) : IR::Type
        inner = parse_text(text[0, text.size - 1], depth)
        return inner if inner.is_a?(IR::Type::Top)
        IR::Type::Union.new([inner, IR::Type::NilTy.new]).normalize
      end

      private def tuple(text : String, depth : Int32) : IR::Type
        inner = text[TUPLE.size, text.size - TUPLE.size - 1]
        return IR::Type::Tuple.new([] of IR::Type) if inner.strip.empty?
        elems = split_list(inner, ',').map do |elem|
          raise Error.new("empty tuple element in #{text}") if elem.empty?
          parse_text(elem, depth + 1)
        end
        IR::Type::Tuple.new(elems)
      end

      private def check_depth(depth : Int32) : Nil
        limit = Limits.max_type_depth
        return unless limit
        if depth.to_i64 > limit
          raise Error.new("type nesting exceeds #{limit} levels (#{Limits::MAX_TYPE_DEPTH_ENV})")
        end
      end
    end

    # Loads a registry from a manifest file.
    module Loader
      extend self

      SCHEMA_VERSION   = 1
      DEFAULT_LANGUAGE = "crystal"

      # The bundled manifest of one language's standard library.
      def self.filename(language : String = DEFAULT_LANGUAGE) : String
        "contracts/#{language}/core.json"
      end

      # One manifest entry as it appears in JSON.
      private struct RawEntry
        include JSON::Serializable

        getter receiver : String
        getter method : String
        getter arity : Int32
        getter params : Array(String)
        getter return_type : String
        getter purity : String
        getter trust : String
      end

      # The whole manifest.
      private struct Manifest
        include JSON::Serializable

        getter schema_version : Int32
        getter namespace : String
        getter contract_set_version : String
        getter target_runtime : String
        getter entries : Array(RawEntry)
      end

      # `TARTAN_CONTRACTS` wins and must exist; otherwise the manifest is looked
      # up in the working directory and then around the running executable.
      def default_path(language : String = DEFAULT_LANGUAGE) : String
        explicit = ENV["TARTAN_CONTRACTS"]?
        # An explicit path is authoritative: no silent fallback, so a typo in
        # CI fails loudly instead of loading the bundled contracts.
        return validated(explicit) if explicit
        filename = Loader.filename(language)
        candidates = [] of String
        candidates << filename
        if executable = Process.executable_path
          dir = File.dirname(executable)
          candidates << File.join(dir, filename)
          candidates << File.join(File.expand_path("..", dir), filename)
        end
        found = candidates.find { |path| File.exists?(path) }
        raise Error.new("contract manifest not found, looked in #{candidates.join(", ")}") unless found
        found
      end

      private def validated(path : String) : String
        return path if File.exists?(path)
        raise Error.new("contract manifest not found at #{path}")
      end

      def load(path : String) : Registry
        manifest = Manifest.from_json(read_manifest(path))
        unless manifest.schema_version == SCHEMA_VERSION
          raise Error.new("unsupported contract manifest schema #{manifest.schema_version} in #{path}")
        end
        validate_manifest(manifest, path)
        Registry.new(
          namespace: manifest.namespace,
          contract_set_version: manifest.contract_set_version,
          target_runtime: manifest.target_runtime,
          entries: manifest.entries.map { |raw| entry(raw, path) },
        )
      rescue ex : JSON::ParseException | File::Error
        raise Error.new("cannot load contract manifest #{path}: #{ex.message}")
      end

      def load_default(language : String = DEFAULT_LANGUAGE) : Registry
        load(default_path(language))
      end

      private def read_manifest(path : String) : String
        if limit = Limits.max_import_bytes
          size = File.size(path)
          if size > limit
            raise Error.new("contract manifest #{path} is #{size} bytes, limit is #{limit} (#{Limits::MAX_IMPORT_BYTES_ENV})")
          end
        end
        File.read(path)
      end

      private def validate_manifest(manifest : Manifest, path : String) : Nil
        if (limit = Limits.max_import_entries) && manifest.entries.size.to_i64 > limit
          raise Error.new("contract manifest #{path} has #{manifest.entries.size} entries, limit is #{limit} (#{Limits::MAX_IMPORT_ENTRIES_ENV})")
        end
        if manifest.namespace.empty? || manifest.contract_set_version.empty? || manifest.target_runtime.empty?
          raise Error.new("contract manifest #{path} has an empty namespace, version or runtime")
        end
        seen = Set(String).new
        manifest.entries.each { |raw| validate_entry(raw, path, seen) }
      end

      private def validate_entry(raw : RawEntry, path : String, seen : Set(String)) : Nil
        key = "#{raw.receiver}##{raw.method}/#{raw.arity}"
        if raw.receiver.empty? || raw.method.empty?
          raise Error.new("contract manifest #{path} has an entry with an empty receiver or method")
        end
        if raw.arity < 0 || raw.params.size != raw.arity || raw.params.any?(&.empty?)
          raise Error.new("contract #{key} in #{path} lists #{raw.params.size} parameter names for arity #{raw.arity}")
        end
        if raw.return_type.strip.empty? || raw.trust.empty?
          raise Error.new("contract #{key} in #{path} has an empty return type or trust level")
        end
        raise Error.new("duplicate contract #{key} in #{path}") if seen.includes?(key)
        seen << key
      end

      private def entry(raw : RawEntry, path : String) : Entry
        key = "#{raw.receiver}##{raw.method}/#{raw.arity}"
        return_type = begin
          TypeParser.parse(raw.return_type)
        rescue ex : Error
          raise Error.new("contract #{key} in #{path}: #{ex.message}")
        end
        purity = begin
          IR::Purity.from_json_token(raw.purity)
        rescue ex : ArgumentError
          raise Error.new("contract #{key} in #{path}: #{ex.message}")
        end
        Entry.new(
          receiver: raw.receiver,
          method: raw.method,
          arity: raw.arity,
          params: raw.params,
          return_type: return_type,
          purity: purity,
          trust: raw.trust,
        )
      end
    end
  end
end
