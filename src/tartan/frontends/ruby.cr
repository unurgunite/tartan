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

        # `Contracts.ruby` holds the same entries as the Crystal manifest but is
        # a separate file, so the claims stay tied to the runtime they describe.
        def translate_file(
          path : String,
          declarations : Contracts::Declarations::Set? = nil,
          globals : Hash(String, IR::Type)? = nil,
        ) : Result
          translate(File.read(path), path, declarations: declarations, globals: globals)
        end

        def translate(
          source : String,
          file : String,
          contracts : Contracts::Registry = Contracts.ruby,
          declarations : Contracts::Declarations::Set? = nil,
          globals : Hash(String, IR::Type)? = nil,
        ) : Result
          tree = Adapter.parse(source, file)
          Syntax::Frontend.translate(
            tree,
            file,
            contracts,
            provider: "ruby",
            untyped_params: true,
            declarations: declarations,
            globals: globals,
            exception_parents: Adapter.exception_parents,
          )
        end
      end
    end
  end
end
