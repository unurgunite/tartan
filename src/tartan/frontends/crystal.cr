require "../ir"
require "../contracts"

require "./syntax/frontend"
require "./crystal/adapter"

module Tartan
  module Frontends
    # The Crystal frontend.
    #
    # Translates a source file into IR methods plus the list of places where
    # the translation had to stay conservative.  Only `crystal/adapter.cr`
    # names the compiler API; everything after the parse is shared with the
    # other frontends.
    module Crystal
      include Syntax

      module Frontend
        extend self

        def translate_file(path : String, declarations : Contracts::Declarations::Set? = nil) : Result
          translate(File.read(path), path, declarations: declarations)
        end

        def translate(
          source : String,
          file : String,
          contracts : Contracts::Registry = Contracts.default,
          declarations : Contracts::Declarations::Set? = nil,
        ) : Result
          Syntax::Frontend.translate(Adapter.parse(source, file), file, contracts, declarations: declarations)
        end
      end
    end
  end
end
