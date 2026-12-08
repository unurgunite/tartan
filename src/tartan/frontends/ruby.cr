require "../ir"
require "../contracts"

require "./syntax/frontend"
require "./ruby/adapter"

module Tartan
  module Frontends
    # The Ruby frontend.
    #
    # Parses with prism, then walks the same neutral tree as the Crystal
    # frontend. Ruby has no type annotations, so a parameter without a contract
    # is `Top` and a method without a declared return type is proved against the
    # type inferred from its body.
    module Ruby
      include Syntax

      module Frontend
        extend self

        # Ruby reuses the primitive contract set: `Integer#+` and friends
        # describe the primitive, not the language. A Ruby-specific manifest
        # arrives with the RBS work.
        def translate_file(path : String) : Result
          translate(File.read(path), path)
        end

        def translate(
          source : String,
          file : String,
          contracts : Contracts::Registry = Contracts.default,
        ) : Result
          Syntax::Frontend.translate(
            Adapter.parse(source, file),
            file,
            contracts,
            provider: "ruby",
            untyped_params: true,
          )
        end
      end
    end
  end
end
