module Tartan
  module IR
    # Effect classification for ANF expressions and methods.
    #
    # Ordering is `Pure < ReadOnly < Stateful < Opaque`; combining two effects
    # yields the stronger one.  Instructions that may observe or mutate shared
    # state are at least `ReadOnly` or `Stateful`; `Opaque` is reserved for
    # effects the IR cannot see through.
    enum Purity
      Pure
      ReadOnly
      Stateful
      Opaque

      def rank : Int32
        value
      end

      def combine(other : Purity) : Purity
        rank >= other.rank ? self : other
      end

      def self.combine(*purities : Purity) : Purity
        purities.max_by?(&.rank) || Purity::Pure
      end

      def to_json_token : String
        case self
        when Pure
          "pure"
        when ReadOnly
          "read_only"
        when Stateful
          "stateful"
        when Opaque
          "opaque"
        else
          raise ArgumentError.new("unknown purity: #{self}")
        end
      end

      def self.from_json_token(token : String) : Purity
        case token
        when "pure"
          Pure
        when "read_only"
          ReadOnly
        when "stateful"
          Stateful
        when "opaque"
          Opaque
        else
          raise ArgumentError.new("unknown purity: #{token}")
        end
      end
    end
  end
end
