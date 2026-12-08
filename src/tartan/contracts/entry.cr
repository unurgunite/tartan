require "digest/sha256"
require "json"

require "../ir"

module Tartan
  # Declarative contracts for the standard library.
  #
  # The frontend must not hardcode method result types: a table in code is a
  # heuristic inside the trusted base.  Contracts live in versioned JSON whose
  # digest enters the certificate manifest, so a change to the table changes the
  # certificate identity.
  module Contracts
    # Raised when the contract manifest is missing or malformed.
    class Error < Exception
    end

    # A receiver's method contract.
    struct Entry
      getter receiver : String
      getter method : String
      getter arity : Int32
      getter params : Array(String)
      getter return_type : IR::Type
      getter purity : IR::Purity
      getter trust : String

      def initialize(
        @receiver : String,
        @method : String,
        @arity : Int32,
        @params : Array(String),
        @return_type : IR::Type,
        @purity : IR::Purity,
        @trust : String,
      )
      end

      # Stable identity of the premise this contract carries, independent of
      # paths and of the TARTAN version (ADR 0002).
      def hypothesis_id : String
        signature = "#{receiver}##{method}/#{arity}->#{return_type.to_lean}"
        payload = %({"provider":"crystal","symbol":"#{receiver}##{method}","arity":#{arity},"signature":"#{signature}"})
        "hyp:sha256:#{Digest::SHA256.hexdigest(payload)}"
      end

      def canonical_json : String
        String.build do |io|
          io << %({"receiver":) << receiver.inspect
          io << %(,"method":) << method.inspect
          io << %(,"arity":) << arity
          io << %(,"params":[)
          params.each_with_index do |param, index|
            io << ", " if index.positive?
            io << param.inspect
          end
          io << %(],"return_type":) << return_type.to_lean
          io << %(,"purity":) << purity.to_json_token.inspect
          io << %(,"trust":) << trust.inspect
          io << '}'
        end
      end
    end

    # An indexed contract set loaded from JSON.
    class Registry
      getter namespace : String
      getter contract_set_version : String
      getter target_runtime : String
      getter entries : Array(Entry)

      def initialize(
        @namespace : String,
        @contract_set_version : String,
        @target_runtime : String,
        @entries : Array(Entry),
      )
      end

      def lookup(receiver : String, method : String, arity : Int32) : Entry?
        @entries.find do |entry|
          entry.receiver == receiver && entry.method == method && entry.arity == arity
        end
      end

      # Digest over the canonically sorted contract set.  Entries are sorted
      # before hashing, so the manifest may list them in any order.
      def contracts_sha256 : String
        rendered = @entries.map(&.canonical_json)
        rendered.sort!
        Digest::SHA256.hexdigest(rendered.join('\n'))
      end

      def size : Int32
        @entries.size
      end
    end
  end
end
