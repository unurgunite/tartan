module Tartan
  module IR
    # Canonical TARTAN type algebra.
    #
    # The hierarchy mirrors `Tartan.Ty` in `lean/Tartan/Types.lean`.  All
    # normalization is deterministic: union/intersection members are sorted
    # by the same canonical key as `Tartan.Ty.key`, so the same structural type
    # always yields the same canonical form regardless of insertion order.
    abstract class Type
      abstract def normalize : Type
      abstract def to_lean : String

      # The canonical sort key of the type, mirroring `Tartan.Ty.key` in Lean.
      #
      # Normalized union and intersection member order is defined by this key,
      # so it has to stay byte-for-byte identical to the Lean encoding for the
      # Crystal law evaluator and `Tartan.Ty.normalize` to agree.
      abstract def lean_key : String

      # Type values behave like immutable values even though the recursive
      # hierarchy needs class storage.  `to_lean` is a structural encoding, so
      # it also gives canonical deduplication a stable hash.
      def ==(other : Type) : Bool
        to_lean == other.to_lean
      end

      def hash(hasher)
        to_lean.hash(hasher)
      end

      # True when the two types are different primitives.
      #
      # Distinct primitives are disjoint in `Tartan.Subtype`: no rule relates
      # them, so an obligation between them has no proof and its failure is a
      # counterexample rather than a limitation of the prover.
      def self.refutable?(inferred : Type, declared : Type) : Bool
        inf = inferred.normalize
        dec = declared.normalize
        primitive?(inf) && primitive?(dec) && inf.to_lean != dec.to_lean
      end

      private def self.primitive?(type : Type) : Bool
        type.is_a?(NilTy) || type.is_a?(BoolTy) ||
          type.is_a?(IntTy) || type.is_a?(FloatTy) ||
          type.is_a?(StringTy) || type.is_a?(SymbolTy)
      end

      # Escape one character for use inside a Lean string literal.
      def self.lean_escape(char : Char) : String
        case char
        when '"'
          "\\\""
        when '\\'
          "\\\\"
        when '\n'
          "\\n"
        when '\r'
          "\\r"
        when '\t'
          "\\t"
        else
          code = char.ord
          code < 0x20 ? "\\u#{code.to_s(16).rjust(4, '0')}" : char.to_s
        end
      end

      # Escape a Crystal string for use as a Lean string literal.
      def self.lean_string(value : String) : String
        String.build do |io|
          io << '"'
          value.each_char { |char| io << lean_escape(char) }
          io << '"'
        end
      end

      # Bottom / `NoReturn`.
      class Bot < Type
        def normalize : Type
          self
        end

        def to_lean : String
          "Tartan.Ty.bot"
        end

        def lean_key : String
          "0"
        end
      end

      # Top / `Object`.
      class Top < Type
        def normalize : Type
          self
        end

        def to_lean : String
          "Tartan.Ty.top"
        end

        def lean_key : String
          "1"
        end
      end

      class NilTy < Type
        def normalize : Type
          self
        end

        def to_lean : String
          "Tartan.Ty.nilTy"
        end

        def lean_key : String
          "2"
        end
      end

      class BoolTy < Type
        def normalize : Type
          self
        end

        def to_lean : String
          "Tartan.Ty.boolTy"
        end

        def lean_key : String
          "3"
        end
      end

      class IntTy < Type
        def normalize : Type
          self
        end

        def to_lean : String
          "Tartan.Ty.intTy"
        end

        def lean_key : String
          "4"
        end
      end

      class FloatTy < Type
        def normalize : Type
          self
        end

        def to_lean : String
          "Tartan.Ty.floatTy"
        end

        def lean_key : String
          "5"
        end
      end

      class StringTy < Type
        def normalize : Type
          self
        end

        def to_lean : String
          "Tartan.Ty.stringTy"
        end

        def lean_key : String
          "6"
        end
      end

      class SymbolTy < Type
        def normalize : Type
          self
        end

        def to_lean : String
          "Tartan.Ty.symbolTy"
        end

        def lean_key : String
          "7"
        end
      end

      # `self` in a declaration: the receiver's own class.  Translation replaces
      # it with the enclosing class name before a theorem is emitted, so it
      # never reaches Lean as an unresolved type.
      class SelfTy < Type
        def normalize : Type
          self
        end

        def to_lean : String
          "Tartan.Ty.top"
        end

        def lean_key : String
          "1"
        end
      end

      # A nominal type such as `Array(Int32)`.
      class Nominal < Type
        getter name : String
        getter args : Array(Type)

        def initialize(@name : String, args : Array(T) = [] of Type) forall T
          @args = args.map { |arg| arg.as(Type) }
        end

        def normalize : Type
          Nominal.new(@name, @args.map(&.normalize))
        end

        def to_lean : String
          rendered_args = @args.map(&.to_lean).join(", ")
          "Tartan.Ty.nominal #{Type.lean_string(@name)} [#{rendered_args}]"
        end

        def lean_key : String
          "8#{@name.size}:#{@name}(#{@args.map(&.lean_key).join(',')})"
        end
      end

      # A union of member types.
      class Union < Type
        getter members : Array(Type)

        def initialize(members : Array(T) = [] of Type) forall T
          @members = members.map { |member| member.as(Type) }
        end

        def normalize : Type
          flattened = flattened_members
          return Type::Top.new if flattened.any?(Type::Top)

          members = flattened.reject(Type::Bot)
          members.sort_by!(&.lean_key)
          members.uniq!

          return Type::Bot.new if members.empty?
          return members[0] if members.size == 1

          Union.new(members)
        end

        private def flattened_members : Array(Type)
          flattened = [] of Type
          @members.each do |member|
            normalized = member.normalize
            if normalized.is_a?(Type::Union)
              flattened.concat(normalized.members)
            else
              flattened << normalized
            end
          end
          flattened
        end

        def to_lean : String
          "Tartan.Ty.union [#{@members.map(&.to_lean).join(", ")}]"
        end

        def lean_key : String
          "9[#{@members.map(&.lean_key).join(',')}]"
        end
      end

      # An intersection of member types.
      class Intersection < Type
        getter members : Array(Type)

        def initialize(members : Array(T) = [] of Type) forall T
          @members = members.map { |member| member.as(Type) }
        end

        def normalize : Type
          flattened = flattened_members
          return Type::Bot.new if flattened.any?(Type::Bot)

          members = flattened.reject(Type::Top)
          members.sort_by!(&.lean_key)
          members.uniq!

          return Type::Top.new if members.empty?
          return members[0] if members.size == 1

          Intersection.new(members)
        end

        private def flattened_members : Array(Type)
          flattened = [] of Type
          @members.each do |member|
            normalized = member.normalize
            if normalized.is_a?(Type::Intersection)
              flattened.concat(normalized.members)
            else
              flattened << normalized
            end
          end
          flattened
        end

        def to_lean : String
          "Tartan.Ty.inter [#{@members.map(&.to_lean).join(", ")}]"
        end

        def lean_key : String
          "a[#{@members.map(&.lean_key).join(',')}]"
        end
      end

      # A fixed-length tuple.
      class Tuple < Type
        getter elems : Array(Type)

        def initialize(elems : Array(T) = [] of Type) forall T
          @elems = elems.map { |elem| elem.as(Type) }
        end

        def normalize : Type
          Tuple.new(@elems.map(&.normalize))
        end

        def to_lean : String
          "Tartan.Ty.tuple [#{@elems.map(&.to_lean).join(", ")}]"
        end

        def lean_key : String
          "b[#{@elems.map(&.lean_key).join(',')}]"
        end
      end

      # A callable procedure.
      class Proc < Type
        getter params : Array(Type)
        getter ret : Type

        def initialize(params : Array(T), @ret : Type) forall T
          @params = params.map { |param| param.as(Type) }
        end

        def normalize : Type
          Proc.new(@params.map(&.normalize), @ret.normalize)
        end

        def to_lean : String
          rendered_params = @params.map(&.to_lean).join(", ")
          "Tartan.Ty.proc [#{rendered_params}] (#{@ret.to_lean})"
        end

        def lean_key : String
          "c[#{@params.map(&.lean_key).join(',')}]->#{@ret.lean_key}"
        end
      end
    end
  end
end
