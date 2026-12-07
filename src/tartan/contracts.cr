require "./ir"
require "./contracts/entry"
require "./contracts/loader"

module Tartan
  # Declarative stdlib contracts (see `contracts/` and ADR 0001).
  module Contracts
    extend self

    @@registry : Registry? = nil

    # A registry built from the default manifest, loaded once per process.
    def default : Registry
      @@registry ||= Loader.load_default
    end

    def reset! : Nil
      @@registry = nil
    end
  end
end
