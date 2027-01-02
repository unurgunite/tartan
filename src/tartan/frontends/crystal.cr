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
          contracts : Contracts::Registry = Contracts.default,
          declarations : Contracts::Declarations::Set? = nil,
          globals : Hash(String, IR::Type)? = nil,
        ) : Result
          tree = Adapter.parse(source, file)
          Syntax::Frontend.translate(
            tree, file, contracts,
            declarations: declarations, globals: globals,
            exception_parents: Adapter.exception_parents,
          )
        end
      end
    end
  end
end
