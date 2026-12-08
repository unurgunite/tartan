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

        def translate_file(path : String) : Result
          translate(File.read(path), path)
        end

        def translate(
          source : String,
          file : String,
          contracts : Contracts::Registry = Contracts.default,
        ) : Result
          Syntax::Frontend.translate(Adapter.parse(source, file), file, contracts)
        end
      end
    end
  end
end
