require "../ir"

module Tartan
  module Laws
    # Raised when a law file cannot be parsed.
    class LawError < Exception
    end

    # A term in the type algebra used by a law.
    #
    # Terms are classes because they nest, and they carry two readings: the
    # Lean text they render to, and the `IR::Type` value they evaluate to in
    # Crystal for the counterexample search.
    abstract class Term
      abstract def to_lean(env : Hash(String, IR::Type)? = nil) : String
      abstract def evaluate(env : Hash(String, IR::Type)) : IR::Type

      # True when the term contains a `normalize` node.
      def uses_normalize? : Bool
        false
      end
    end

    # A law variable, bound by the law header.
    class Var < Term
      getter name : String

      def initialize(@name : String)
      end

      def to_lean(env : Hash(String, IR::Type)? = nil) : String
        if env
          value = env[@name]? || raise LawError.new("law variable #{@name} is not bound")
          return value.to_lean
        end
        @name.gsub(/[^A-Za-z0-9_]/, "_")
      end

      def evaluate(env : Hash(String, IR::Type)) : IR::Type
        env[@name]? || raise LawError.new("law variable #{@name} is not bound")
      end
    end

    # A primitive type constructor such as `int` or `bot`.
    class Atom < Term
      getter name : String

      def initialize(@name : String)
      end

      def to_lean(env : Hash(String, IR::Type)? = nil) : String
        atom_lean
      end

      def evaluate(env : Hash(String, IR::Type)) : IR::Type
        case @name
        when "bot"    then IR::Type::Bot.new
        when "top"    then IR::Type::Top.new
        when "nil"    then IR::Type::NilTy.new
        when "bool"   then IR::Type::BoolTy.new
        when "int"    then IR::Type::IntTy.new
        when "float"  then IR::Type::FloatTy.new
        when "string" then IR::Type::StringTy.new
        when "symbol" then IR::Type::SymbolTy.new
        else               raise LawError.new("unknown type atom #{@name}")
        end
      end

      private def atom_lean : String
        case @name
        when "bot"    then "Tartan.Ty.bot"
        when "top"    then "Tartan.Ty.top"
        when "nil"    then "Tartan.Ty.nilTy"
        when "bool"   then "Tartan.Ty.boolTy"
        when "int"    then "Tartan.Ty.intTy"
        when "float"  then "Tartan.Ty.floatTy"
        when "string" then "Tartan.Ty.stringTy"
        when "symbol" then "Tartan.Ty.symbolTy"
        else               raise LawError.new("unknown type atom #{@name}")
        end
      end
    end

    # A list-valued constructor: `union([...])`, `inter([...])`, `tuple([...])`.
    class Compound < Term
      getter kind : String
      getter members : Array(Term)

      def initialize(@kind : String, @members : Array(Term))
      end

      def to_lean(env : Hash(String, IR::Type)? = nil) : String
        rendered = @members.map(&.to_lean(env)).join(", ")
        "Tartan.Ty.#{@kind} [#{rendered}]"
      end

      def evaluate(env : Hash(String, IR::Type)) : IR::Type
        values = @members.map(&.evaluate(env))
        case @kind
        when "union" then IR::Type::Union.new(values)
        when "inter" then IR::Type::Intersection.new(values)
        when "tuple" then IR::Type::Tuple.new(values)
        else              raise LawError.new("unknown type constructor #{@kind}")
        end
      end

      def uses_normalize? : Bool
        @members.any?(&.uses_normalize?)
      end
    end

    # A nominal type: `nominal("Array", [...])`.
    class Nominal < Term
      getter name : String
      getter args : Array(Term)

      def initialize(@name : String, @args : Array(Term))
      end

      def to_lean(env : Hash(String, IR::Type)? = nil) : String
        rendered = @args.map(&.to_lean(env)).join(", ")
        "Tartan.Ty.nominal #{IR::Type.lean_string(@name)} [#{rendered}]"
      end

      def evaluate(env : Hash(String, IR::Type)) : IR::Type
        IR::Type::Nominal.new(@name, @args.map(&.evaluate(env)))
      end

      def uses_normalize? : Bool
        @args.any?(&.uses_normalize?)
      end
    end

    # Canonicalization applied to a term.
    class Normalize < Term
      getter inner : Term

      def initialize(@inner : Term)
      end

      def to_lean(env : Hash(String, IR::Type)? = nil) : String
        "Tartan.Ty.normalize (#{@inner.to_lean(env)})"
      end

      def evaluate(env : Hash(String, IR::Type)) : IR::Type
        @inner.evaluate(env).normalize
      end

      def uses_normalize? : Bool
        true
      end
    end

    # One law: `∀ params, requires → ensures`.
    class Law
      getter name : String
      getter params : Array(String)
      getter requires : Array(Tuple(Term, Term))
      getter ensures : Tuple(Term, Term)
      getter proof : String?
      getter file : String
      getter line : Int32

      def initialize(
        @name : String,
        @params : Array(String),
        @requires : Array(Tuple(Term, Term)),
        @ensures : Tuple(Term, Term),
        @proof : String?,
        @file : String,
        @line : Int32,
      )
      end
    end

    # Parses law files.
    #
    # The format is line-oriented:
    #
    #     law normalize_idempotent (t : Ty)
    #       ensures normalize(normalize(t)) = normalize(t)
    #       proof intro t; exact Tartan.normalize_idempotent t
    module Parser
      extend self

      ATOMS = %w[bot top nil bool int float string symbol]

      def parse(source : String, file : String = "<law>") : Array(Law)
        laws = [] of Law
        current : LawBuilder? = nil
        source.each_line.with_index(1) do |raw, number|
          line = raw.strip
          next if line.empty? || line.starts_with?('#')
          if line.starts_with?("law ")
            laws << finish(current, file) if current
            current = start_builder(line, number)
          else
            builder = current || raise LawError.new("#{file}:#{number}: clause outside a law")
            clause(builder, line, number)
          end
        end
        laws << finish(current, file) if current
        raise LawError.new("#{file}: no law declarations found") if laws.empty?
        laws
      end

      class LawBuilder
        property name : String
        property params : Array(String)
        property line : Int32
        property requires = [] of Tuple(Term, Term)
        property ensures : Tuple(Term, Term)? = nil
        property proof : String? = nil

        def initialize(@name : String, @params : Array(String), @line : Int32)
        end
      end

      private def start_builder(line : String, number : Int32) : LawBuilder
        rest = line.lchop("law ").strip
        space = rest.index(' ') || raise LawError.new("line #{number}: law needs a parameter list")
        name = rest[0, space]
        params = parse_params(rest[space..], number)
        LawBuilder.new(name, params, number)
      end

      private def parse_params(text : String, number : Int32) : Array(String)
        inner = text.strip
        unless inner.starts_with?("(") && inner.ends_with?(")")
          raise LawError.new("line #{number}: parameters must look like (x : Ty)")
        end
        inner[1..-2].split(')').map(&.strip).reject(&.empty?).map do |part|
          part = part.lstrip('(').strip
          pieces = part.split(':')
          unless pieces.size == 2 && pieces[1].strip == "Ty"
            raise LawError.new("line #{number}: parameter #{part} must be declared as : Ty")
          end
          name = pieces[0].strip
          raise LawError.new("line #{number}: parameter name is empty") if name.empty?
          name
        end
      end

      private def clause(builder : LawBuilder, line : String, number : Int32) : Nil
        if line.starts_with?("requires ")
          builder.requires << parse_equation(line.lchop("requires "), builder, number)
        elsif line.starts_with?("ensures ")
          raise LawError.new("line #{number}: a law has one ensures clause") if builder.ensures
          builder.ensures = parse_equation(line.lchop("ensures "), builder, number)
        elsif line.starts_with?("proof ")
          builder.proof = line.lchop("proof ").strip
        else
          raise LawError.new("line #{number}: unknown clause #{line}")
        end
      end

      private def parse_equation(text : String, builder : LawBuilder, number : Int32) : Tuple(Term, Term)
        sides = split_equals(text.strip)
        unless sides.size == 2
          raise LawError.new("line #{number}: expected one '=' in #{text.strip}")
        end
        {term(sides[0], builder, number), term(sides[1], builder, number)}
      end

      private def split_equals(text : String) : Array(String)
        depth = 0
        in_string = false
        text.each_char.with_index do |char, index|
          in_string = !in_string if char == '"'
          next if in_string
          depth += 1 if char == '(' || char == '['
          depth -= 1 if char == ')' || char == ']'
          return [text[0, index], text[(index + 1)..]] if char == '=' && depth == 0
        end
        [] of String
      end

      private def term(text : String, builder : LawBuilder, number : Int32) : Term
        parser = TermParser.new(text.strip, builder.params, number)
        result = parser.parse_term
        parser.expect_end
        result
      end

      # Recursive descent over one term.  The grammar is small on purpose:
      # variables, atoms, the list constructors, nominal types and normalize.
      private class TermParser
        def initialize(@text : String, @params : Array(String), @number : Int32)
          @index = 0
        end

        def parse_term : Term
          skip_space
          name = identifier
          skip_space
          if current == '('
            @index += 1
            return call(name)
          end
          return Var.new(name) if @params.includes?(name)
          return Atom.new(name) if ATOMS.includes?(name)
          raise LawError.new("line #{@number}: unknown term #{name}")
        end

        def expect_end : Nil
          skip_space
          return if @index >= @text.size
          raise LawError.new("line #{@number}: unexpected text #{@text[@index..]}")
        end

        private def call(name : String) : Term
          case name
          when "union", "inter", "tuple"
            members = list
            expect_char(')')
            Compound.new(name, members)
          when "nominal"
            skip_space
            label = string_literal
            skip_space
            expect_char(',')
            args = list
            expect_char(')')
            Nominal.new(label, args)
          when "normalize"
            inner = parse_term
            expect_char(')')
            Normalize.new(inner)
          else
            raise LawError.new("line #{@number}: unknown type constructor #{name}")
          end
        end

        private def list : Array(Term)
          skip_space
          expect_char('[')
          members = [] of Term
          skip_space
          if current == ']'
            @index += 1
            return members
          end
          loop do
            members << parse_term
            skip_space
            if current == ','
              @index += 1
              next
            end
            expect_char(']')
            break
          end
          members
        end

        private def string_literal : String
          expect_char('"')
          start = @index
          while @index < @text.size && @text[@index] != '"'
            @index += 1
          end
          raise LawError.new("line #{@number}: unterminated string") if @index >= @text.size
          value = @text[start, @index - start]
          @index += 1
          value
        end

        private def identifier : String
          start = @index
          while @index < @text.size && (@text[@index].ascii_alphanumeric? || @text[@index] == '_')
            @index += 1
          end
          raise LawError.new("line #{@number}: expected a term") if @index == start
          @text[start, @index - start]
        end

        private def expect_char(char : Char) : Nil
          skip_space
          unless current == char
            raise LawError.new("line #{@number}: expected #{char} in #{@text}")
          end
          @index += 1
        end

        private def current : Char?
          @text[@index]?
        end

        private def skip_space : Nil
          while @index < @text.size && @text[@index].whitespace?
            @index += 1
          end
        end
      end

      private def finish(builder : LawBuilder, file : String) : Law
        ensures = builder.ensures || raise LawError.new("#{file}:#{builder.line}: law #{builder.name} has no ensures clause")
        Law.new(builder.name, builder.params, builder.requires, ensures, builder.proof, file, builder.line)
      end
    end
  end
end

module Tartan
  module Laws
    # Evaluates a law over concrete types and searches for a counterexample.
    #
    # The pool is ordered from the simplest type to the most structured one, so
    # the first violation in lexicographic order is already small; a greedy pass
    # then tries to replace each parameter with an earlier pool entry while the
    # violation holds.
    module Evaluate
      extend self

      def pool : Array(IR::Type)
        [
          IR::Type::Bot.new,
          IR::Type::Top.new,
          IR::Type::NilTy.new,
          IR::Type::BoolTy.new,
          IR::Type::IntTy.new,
          IR::Type::FloatTy.new,
          IR::Type::StringTy.new,
          IR::Type::SymbolTy.new,
          IR::Type::Nominal.new("Array", [IR::Type::IntTy.new.as(IR::Type)]),
          IR::Type::Union.new([IR::Type::IntTy.new.as(IR::Type), IR::Type::Bot.new.as(IR::Type)]),
          IR::Type::Union.new([IR::Type::IntTy.new.as(IR::Type), IR::Type::StringTy.new.as(IR::Type)]),
          IR::Type::Intersection.new([IR::Type::IntTy.new.as(IR::Type), IR::Type::StringTy.new.as(IR::Type)]),
          IR::Type::Tuple.new([IR::Type::IntTy.new.as(IR::Type), IR::Type::StringTy.new.as(IR::Type)]),
          IR::Type::Union.new([
            IR::Type::Union.new([IR::Type::IntTy.new.as(IR::Type), IR::Type::Bot.new.as(IR::Type)]),
            IR::Type::StringTy.new.as(IR::Type),
          ]),
          IR::Type::Union.new([IR::Type::NilTy.new.as(IR::Type), IR::Type::IntTy.new.as(IR::Type)]),
          IR::Type::Union.new([
            IR::Type::SymbolTy.new.as(IR::Type),
            IR::Type::StringTy.new.as(IR::Type),
            IR::Type::NilTy.new.as(IR::Type),
            IR::Type::IntTy.new.as(IR::Type),
            IR::Type::FloatTy.new.as(IR::Type),
            IR::Type::BoolTy.new.as(IR::Type),
          ]),
          IR::Type::Intersection.new([IR::Type::StringTy.new.as(IR::Type), IR::Type::NilTy.new.as(IR::Type)]),
          IR::Type::Nominal.new("Array", [
            IR::Type::Union.new([IR::Type::NilTy.new.as(IR::Type), IR::Type::IntTy.new.as(IR::Type)]),
          ]),
          IR::Type::Tuple.new([
            IR::Type::Union.new([IR::Type::NilTy.new.as(IR::Type), IR::Type::IntTy.new.as(IR::Type)]),
            IR::Type::StringTy.new.as(IR::Type),
          ]),
          IR::Type::Proc.new(
            [IR::Type::IntTy.new.as(IR::Type)],
            IR::Type::Union.new([IR::Type::NilTy.new.as(IR::Type), IR::Type::StringTy.new.as(IR::Type)]),
          ),
          IR::Type::Union.new([
            IR::Type::Proc.new([IR::Type::IntTy.new.as(IR::Type)], IR::Type::StringTy.new.as(IR::Type)),
            IR::Type::Tuple.new([IR::Type::IntTy.new.as(IR::Type)]),
            IR::Type::Nominal.new("Array", [IR::Type::IntTy.new.as(IR::Type)]),
            IR::Type::Intersection.new([IR::Type::IntTy.new.as(IR::Type), IR::Type::StringTy.new.as(IR::Type)]),
          ]),
          IR::Type::Union.new([
            IR::Type::Union.new([IR::Type::NilTy.new.as(IR::Type), IR::Type::IntTy.new.as(IR::Type)]),
            IR::Type::StringTy.new.as(IR::Type),
          ]),
        ]
      end

      # True when the requires clauses hold and the ensures clause does not.
      def violates?(law : Law, env : Hash(String, IR::Type)) : Bool
        return false unless law.requires.all? { |(left, right)| evaluate(left, env) == evaluate(right, env) }
        lhs, rhs = law.ensures
        evaluate(lhs, env) != evaluate(rhs, env)
      end

      def evaluate(term : Term, env : Hash(String, IR::Type)) : IR::Type
        term.evaluate(env)
      end

      def witness_for(law : Law) : Hash(String, IR::Type)?
        found = search(law, 0, {} of String => IR::Type)
        found ? shrink(law, found) : nil
      end

      private def search(law : Law, depth : Int32, env : Hash(String, IR::Type)) : Hash(String, IR::Type)?
        return env.dup if depth >= law.params.size && violates?(law, env)
        return if depth >= law.params.size
        pool.each do |candidate|
          env[law.params[depth]] = candidate
          if found = search(law, depth + 1, env)
            return found
          end
        end
        nil
      end

      # Replaces each parameter with an earlier pool entry while the violation
      # still holds.  Repeats until a full pass changes nothing.
      def shrink(law : Law, env : Hash(String, IR::Type)) : Hash(String, IR::Type)
        current = env.dup
        improved = true
        while improved
          improved = false
          law.params.each do |param|
            value = current[param]?
            next unless value
            index = pool.index { |candidate| candidate == value }
            next unless index
            pool[0, index].each do |candidate|
              trial = current.dup
              trial[param] = candidate
              next unless violates?(law, trial)
              current = trial
              improved = true
              break
            end
          end
        end
        current
      end
    end
  end
end
