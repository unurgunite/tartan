require "json"
require "./declarations"

module Tartan
  module Contracts
    # Trust policy for signatures loaded from a gem's RBS collection.
    #
    # A gem signature is an external claim, not a fact proved by TARTAN.  It is
    # used as an explicit assumption unless the gem, version and canonical
    # digest appear in the allowlist or the caller passes --trust-gem-rbs.
    module GemRbs
      extend self

      DEFAULT_ALLOWLIST = "contracts/gem_rbs_allowlist.json"

      private struct RawEntry
        include JSON::Serializable

        getter gem : String
        getter version : String
        getter digest : String
      end

      private struct Allowlist
        include JSON::Serializable

        getter schema_version : Int32
        getter entries : Array(RawEntry) = [] of RawEntry
      end

      def allowlist_path : String
        ENV["TARTAN_GEM_RBS_ALLOWLIST"]? || DEFAULT_ALLOWLIST
      end

      def apply(set : Declarations::Set, trust_flag : Bool = false, path : String? = nil) : Declarations::Set
        return set unless set.external?
        if trust_flag || allowlisted?(set, path)
          set.trusted = true
        end
        set
      end

      def allowlisted?(set : Declarations::Set, path : String? = nil) : Bool
        external = set.external
        return false unless external
        file = path || allowlist_path
        return false unless File.file?(file)
        document = Allowlist.from_json(File.read(file))
        raise Contracts::Error.new("unsupported gem RBS allowlist schema #{document.schema_version}") unless document.schema_version == 1
        document.entries.any? do |entry|
          entry.gem == external.gem && entry.version == external.version && entry.digest == external.digest
        end
      rescue ex : JSON::ParseException | File::Error
        raise Contracts::Error.new("cannot read gem RBS allowlist #{file}: #{ex.message}")
      end
    end
  end
end
