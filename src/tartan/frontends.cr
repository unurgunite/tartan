require "./contracts"
require "./frontends/crystal"
require "./frontends/ruby"

module Tartan
  # The frontends, picked by what the caller named.
  module Frontends
    extend self

    # A source file is a source file: the command names the path, not the
    # language.
    def translate_file(path : String, declarations : Contracts::Declarations::Set? = nil) : Syntax::Result
      return Ruby::Frontend.translate_file(path, declarations) if path.ends_with?(".rb")
      Crystal::Frontend.translate_file(path, declarations)
    end

    # The same translation for source that has no file on disk, so a daemon can
    # check a buffer a client holds.  The path is the name the diagnostics
    # carry, and its extension picks the frontend.
    def translate(source : String, path : String, declarations : Contracts::Declarations::Set? = nil) : Syntax::Result
      return Ruby::Frontend.translate(source, path, declarations: declarations) if path.ends_with?(".rb")
      Crystal::Frontend.translate(source, path, declarations: declarations)
    end
  end
end
