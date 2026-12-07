require "../../src/tartan"

module Tartan
  module SpecSupport
    # Golden methods produced by the Crystal frontend from `samples/crystal/demo.cr`.
    #
    # The same fixtures feed `scripts/generate_golden.cr` and the golden spec, so the
    # committed modules are exactly what the frontend and emitter produce today.
    module CrystalGoldenFixtures
      extend self

      alias Fixture = Tuple(String, Tartan::IR::Method)

      SAMPLE_PATH = File.expand_path("../../samples/crystal/demo.cr", __DIR__)

      # Methods translated from the sample file, one golden module per method.
      def all : Array(Fixture)
        result = Tartan::Frontends::Crystal::Frontend.translate_file(SAMPLE_PATH)
        unless result.cutoffs.empty?
          raise "sample has cutoffs: #{result.cutoffs.map(&.message).join(", ")}"
        end
        result.methods.map { |method| {stem_for(method.name), method} }
      end

      private def stem_for(name : String) : String
        "Crystal" + name.split('_').map(&.capitalize).join
      end
    end
  end
end
