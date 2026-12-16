require "./entry"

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
        "self"    => IR::Type::SelfTy.new,
      }

      NILABLE = '?'
      TUPLE   = "Tuple("

      def parse(text : String) : IR::Type
        text = text.strip
        members = split_union(text)
        return parse_atom(members.first) if members.size == 1
        IR::Type::Union.new(members.map { |member| parse_atom(member) }).normalize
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

      private def parse_atom(text : String) : IR::Type
        text = text.strip
        return PRIMITIVES[text] if PRIMITIVES.has_key?(text)
        return nilable(text) if text.ends_with?(NILABLE)
        return tuple(text) if text.starts_with?(TUPLE) && text.ends_with?(')')
        if (open = text.index('(')) && text.ends_with?(')')
          name = text[0, open]
          inner = text[(open + 1)..-2]
          return IR::Type::Nominal.new(name, split_list(inner, ',').map { |arg| parse_atom(arg) })
        end
        IR::Type::Nominal.new(text)
      end

      private def nilable(text : String) : IR::Type
        inner = parse_atom(text[0, text.size - 1])
        return inner if inner.is_a?(IR::Type::Top)
        IR::Type::Union.new([inner, IR::Type::NilTy.new]).normalize
      end

      private def tuple(text : String) : IR::Type
        inner = text[TUPLE.size, text.size - TUPLE.size - 1]
        IR::Type::Tuple.new(inner.empty? ? [] of IR::Type : split_list(inner, ',').map { |elem| parse_atom(elem) })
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
        manifest = Manifest.from_json(File.read(path))
        unless manifest.schema_version == SCHEMA_VERSION
          raise Error.new("unsupported contract manifest schema #{manifest.schema_version} in #{path}")
        end
        Registry.new(
          namespace: manifest.namespace,
          contract_set_version: manifest.contract_set_version,
          target_runtime: manifest.target_runtime,
          entries: manifest.entries.map { |raw| entry(raw) },
        )
      rescue ex : JSON::ParseException | File::Error
        raise Error.new("cannot load contract manifest #{path}: #{ex.message}")
      end

      def load_default(language : String = DEFAULT_LANGUAGE) : Registry
        load(default_path(language))
      end

      private def entry(raw : RawEntry) : Entry
        Entry.new(
          receiver: raw.receiver,
          method: raw.method,
          arity: raw.arity,
          params: raw.params,
          return_type: TypeParser.parse(raw.return_type),
          purity: IR::Purity.from_json_token(raw.purity),
          trust: raw.trust,
        )
      end
    end
  end
end
