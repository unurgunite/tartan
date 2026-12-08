require "digest/sha256"

require "./type"

module Tartan
  module IR
    # A claim the frontend could not prove.
    #
    # A `Top`-typed call is sound but erases information, and a custom axiom
    # breaks the kernel promise.  The third option is a `Prop` parameter of the
    # generated theorem, recorded here so the certificate lists the premise in
    # the open (ADR 0002).
    #
    # The identity is a digest over the semantic fields only: provider, symbol,
    # contract and the Lean proposition.  Paths and the TARTAN version stay out
    # of it, so moving a file does not change the premise.
    struct Hypothesis
      getter provider : String
      getter symbol : String
      getter contract : String
      getter lean_prop : String

      def initialize(
        @provider : String,
        @symbol : String,
        @contract : String,
        @lean_prop : String,
      )
        raise ArgumentError.new("hypothesis provider must not be empty") if @provider.empty?
        raise ArgumentError.new("hypothesis symbol must not be empty") if @symbol.empty?
        raise ArgumentError.new("hypothesis contract must not be empty") if @contract.empty?
        raise ArgumentError.new("hypothesis proposition must not be empty") if @lean_prop.empty?
      end

      # Stable premise identity, `hyp:sha256:<hex>`.
      def id : String
        "hyp:sha256:#{Digest::SHA256.hexdigest(canonical_json)}"
      end

      def canonical_json : String
        String.build do |io|
          io << %({"provider":) << provider.inspect
          io << %(,"symbol":) << symbol.inspect
          io << %(,"contract":) << contract.inspect
          io << %(,"lean_prop":) << lean_prop.inspect
          io << '}'
        end
      end
    end
  end
end
