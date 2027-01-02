module Tartan
  module Contracts
    module Converter
      # What an RBS source set declares before any signature is read: type
      # aliases, interface names, class and module owners, and the type
      # parameters each owner takes.  A type name that is one of these is not a
      # class at runtime, so resolving it against this table keeps an alias or
      # an interface from becoming a nominal type no value can satisfy.
      class RbsSymbols
        getter aliases : Hash(String, String)
        getter generic_aliases : Set(String)
        getter interfaces : Set(String)
        getter owners : Set(String)
        getter type_parameters : Hash(String, Set(String))

        def initialize
          @aliases = {} of String => String
          @generic_aliases = Set(String).new
          @interfaces = Set(String).new
          @owners = Set(String).new
          @type_parameters = {} of String => Set(String)
        end

        def self.scan(source : String) : RbsSymbols
          symbols = new
          symbols.scan_source(source)
          symbols
        end

        def merge!(other : RbsSymbols) : Nil
          @aliases.merge!(other.aliases)
          @generic_aliases.concat(other.generic_aliases)
          @interfaces.concat(other.interfaces)
          @owners.concat(other.owners)
          other.type_parameters.each do |owner, names|
            (@type_parameters[owner] ||= Set(String).new).concat(names)
          end
        end

        # Each declaration is qualified the way the signature parser qualifies
        # an owner, so a name inside `module Prime` is known as
        # `Prime::PseudoPrimeGenerator` rather than by its bare name.
        def scan_source(source : String) : Nil
          blocks = [] of Bool
          owners = [] of String
          lines = source.lines
          index = 0
          while index < lines.size
            text = strip_comment(lines[index]).strip
            index += 1
            next if text.empty?
            index = scan_line(text, lines, index, owners, blocks)
          end
        end

        private def scan_line(
          text : String,
          lines : Array(String),
          index : Int32,
          owners : Array(String),
          blocks : Array(Bool),
        ) : Int32
          if text == "end"
            owners.pop if blocks.pop?
            index
          elsif declaration = container(text)
            declare_container(declaration, owners, blocks)
            index
          elsif text.starts_with?("interface ")
            declare_interface(text, owners, blocks)
            index
          elsif declaration = type_alias(text)
            declare_alias(declaration, owners.last?, lines, index)
          else
            index
          end
        end

        private def declare_interface(text : String, owners : Array(String), blocks : Array(Bool)) : Nil
          qualified = qualify(owners.last?, text.split(/\s+/, 2)[1].strip)
          @interfaces << qualified
          @owners << qualified
          blocks << false
        end

        private def declare_container(
          declaration : Tuple(String, Set(String)),
          owners : Array(String),
          blocks : Array(Bool),
        ) : Nil
          name, parameters = declaration
          qualified = qualify(owners.last?, name)
          @owners << qualified
          @type_parameters[qualified] = parameters unless parameters.empty?
          blocks << true
          owners << qualified
        end

        private def declare_alias(
          declaration : Tuple(String, Bool, String),
          parent : String?,
          lines : Array(String),
          index : Int32,
        ) : Int32
          name, parameters, body = declaration
          qualified = qualify(parent, name)
          if parameters
            @generic_aliases << qualified
            return index
          end
          @aliases[qualified] = continuation(lines, index, body)
          continuation_end(lines, index, body)
        end

        # An alias body may continue on following lines that start with `|` or
        # `&`, which is how RBS writes a long union or intersection.
        private def continuation(lines : Array(String), start : Int32, body : String) : String
          index = start
          text = body
          while index < lines.size
            next_text = strip_comment(lines[index]).strip
            break unless next_text.starts_with?('|') || next_text.starts_with?('&')
            text = "#{text} #{next_text}"
            index += 1
          end
          text
        end

        private def continuation_end(lines : Array(String), start : Int32, body : String) : Int32
          index = start
          while index < lines.size
            next_text = strip_comment(lines[index]).strip
            break unless next_text.starts_with?('|') || next_text.starts_with?('&')
            index += 1
          end
          index
        end

        private def container(text : String) : Tuple(String, Set(String))?
          match = /\A(?:class|module)\s+(::)?([A-Za-z_][A-Za-z0-9_:]*)(?:\[([^\]]*)\])?/.match(text)
          return unless match
          name = match[1]? ? "::#{match[2]}" : match[2]
          parameters = match[3]? ? parameter_names(match[3]) : Set(String).new
          {name, parameters}
        end

        private def type_alias(text : String) : Tuple(String, Bool, String)?
          match = /\Atype\s+([A-Za-z_][A-Za-z0-9_:]*)(?:\[([^\]]*)\])?\s*=\s*(.+)\z/.match(text)
          return unless match
          {match[1], !match[2]?.nil?, match[3]}
        end

        private def parameter_names(text : String) : Set(String)
          names = Set(String).new
          TypeReader.split_top(text, ',').each do |token|
            name = token.strip.split(/\s+/).last? || ""
            names << name if name.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
          end
          names
        end

        private def qualify(parent : String?, name : String) : String
          return name.lstrip(':') if name.starts_with?("::")
          return name if parent.nil? || parent.empty?
          "#{parent}::#{name}"
        end

        # ---------------------------------------------------------------
        # Resolution
        # ---------------------------------------------------------------

        # The owner and each enclosing namespace, nearest first.
        private def scopes(owner : String?) : Array(String)
          return [] of String if owner.nil? || owner.empty?
          parts = owner.split("::")
          result = [] of String
          parts.size.downto(1) { |size| result << parts[0, size].join("::") }
          result
        end

        private def candidates(name : String, owner : String?) : Array(String)
          return [name.lstrip(':')] if name.starts_with?("::")
          result = [] of String
          scopes(owner).each { |scope| result << "#{scope}::#{name}" }
          result << name
          result
        end

        def type_parameter?(name : String, owner : String?) : Bool
          return false if name.includes?("::")
          scopes(owner).any? do |scope|
            parameters = @type_parameters[scope]?
            parameters ? parameters.includes?(name) : false
          end
        end

        def alias_for(name : String, owner : String?) : Tuple(String, String)?
          candidates(name, owner).each do |candidate|
            if body = @aliases[candidate]?
              return {candidate, body}
            end
          end
          nil
        end

        def generic_alias?(name : String, owner : String?) : Bool
          candidates(name, owner).any? { |candidate| @generic_aliases.includes?(candidate) }
        end

        def interface?(name : String, owner : String?) : Bool
          candidates(name, owner).any? { |candidate| @interfaces.includes?(candidate) }
        end

        def known_owner?(name : String, owner : String?) : Bool
          candidates(name, owner).any? { |candidate| @owners.includes?(candidate) }
        end

        # The owner's own type, which is what `self` and `instance` mean in a
        # signature.  A primitive owner keeps its primitive type so a reopened
        # `Integer` does not turn into a nominal class.
        def owner_type(owner : String?) : IR::Type
          return IR::Type::Top.new if owner.nil? || owner.empty?
          case owner
          when "Integer"               then IR::Type::IntTy.new
          when "Float"                 then IR::Type::FloatTy.new
          when "String"                then IR::Type::StringTy.new
          when "Symbol"                then IR::Type::SymbolTy.new
          when "NilClass"              then IR::Type::NilTy.new
          when "TrueClass"             then IR::Type::BoolTy.new
          when "FalseClass"            then IR::Type::BoolTy.new
          when "Object", "BasicObject" then IR::Type::Top.new
          else                              IR::Type::Nominal.new(owner)
          end
        end

        # Rewrites every name in `type` that the source set declares rather
        # than models: type parameters and interfaces become `top`, aliases are
        # expanded, and a relative class name gains its namespace.  `self` is
        # the owner's own type.  A name nothing describes keeps its nominal form
        # so the runtime harness still checks it against a real class.
        def resolve(type : IR::Type, owner : String?, expanding : Set(String) = Set(String).new) : IR::Type
          case type
          when IR::Type::SelfTy       then owner_type(owner)
          when IR::Type::Union        then IR::Type::Union.new(type.members.map { |member| resolve(member, owner, expanding) }).normalize
          when IR::Type::Intersection then IR::Type::Intersection.new(type.members.map { |member| resolve(member, owner, expanding) }).normalize
          when IR::Type::Tuple        then IR::Type::Tuple.new(type.elems.map { |element| resolve(element, owner, expanding) })
          when IR::Type::Proc         then IR::Type::Proc.new(type.params.map { |param| resolve(param, owner, expanding) }, resolve(type.ret, owner, expanding))
          when IR::Type::Nominal      then resolve_nominal(type, owner, expanding)
          else                             type
          end
        end

        private def resolve_nominal(type : IR::Type::Nominal, owner : String?, expanding : Set(String)) : IR::Type
          name = type.name
          absolute = name.starts_with?("::")
          return IR::Type::Top.new if type_parameter?(name, owner)
          if found = alias_for(name, owner)
            alias_name, body = found
            return IR::Type::Top.new if expanding.includes?(alias_name)
            expanding << alias_name
            expanded = expand_alias(alias_name, body, expanding)
            expanding.delete(alias_name)
            return expanded
          end
          return IR::Type::Top.new if generic_alias?(name, owner)
          return IR::Type::Top.new if interface?(name, owner)
          return IR::Type::Top.new if alias_like?(name)
          qualified = candidates(name, owner).find { |candidate| @owners.includes?(candidate) }
          args = type.args.map { |argument| resolve(argument, owner, expanding) }
          resolved = qualified || (absolute ? name.lstrip(':') : name)
          IR::Type::Nominal.new(resolved, args)
        end

        private def expand_alias(alias_name : String, body : String, expanding : Set(String)) : IR::Type
          parts = alias_name.split("::")
          owner = parts.size > 1 ? parts[0..-2].join("::") : nil
          resolve(TypeReader.read_rbs(body), owner, expanding)
        rescue Unsupported | Contracts::Error
          IR::Type::Top.new
        end

        # In RBS a class name starts with an uppercase letter; a lowercase or
        # underscore name is an alias, an interface or a type variable.  One the
        # input set does not declare is unknown, so it becomes untyped rather
        # than a nominal class no Ruby value can have.
        private def alias_like?(name : String) : Bool
          !name.split("::").last.matches?(/\A[A-Z]/)
        end

        private def strip_comment(line : String) : String
          line.split('#', 2).first
        end
      end
    end
  end
end
