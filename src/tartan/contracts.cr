require "./ir"
require "./contracts/entry"
require "./contracts/loader"
require "./contracts/declarations"
require "./contracts/converter"
require "./contracts/decl_check"
require "./contracts/gem_rbs"

module Tartan
  # Declarative stdlib contracts (see `contracts/` and ADR 0001).
  module Contracts
    extend self

    @@registry : Registry? = nil
    @@ruby : Registry? = nil

    # A registry built from the default manifest, loaded once per process.
    def default : Registry
      @@registry ||= Loader.load_default
    end

    # The Ruby standard library contracts.
    #
    # Same entries as Crystal today, but a separate manifest keeps the claims
    # tied to the runtime they describe.
    def ruby : Registry
      @@ruby ||= Loader.load_default("ruby")
    end

    def reset! : Nil
      @@registry = nil
      @@ruby = nil
    end
  end
end
