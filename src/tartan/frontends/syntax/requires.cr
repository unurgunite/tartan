module Tartan
  module Frontends
    module Syntax
      # Finds the file a `require` names.  A relative target resolves against the
      # requiring file; another target is searched from that file's directory
      # outward through the `lib` and `src` directories of each ancestor.  An
      # absolute path is used as spelled.
      module RequirePaths
        extend self

        def resolve(required : String, dir : String, extension : String, relative : Bool = false) : String?
          if relative || required.starts_with?("./") || required.starts_with?("../")
            return existing(File.expand_path(required, dir), extension)
          end
          return existing(required, extension) if Path[required].absolute?

          root = dir
          loop do
            [root, File.join(root, "lib"), File.join(root, "src")].each do |base|
              candidates(base, required, extension).each do |candidate|
                path = existing(candidate, extension)
                return path if path
              end
            end
            parent = File.dirname(root)
            break if parent == root
            root = parent
          end
          nil
        end

        # Lookup conventions for a search root: the path itself, a same-named
        # nested file, and the `shard/src` layouts.
        private def candidates(base : String, required : String, extension : String) : Array(String)
          normalized = required.ends_with?(extension) ? required[0...-extension.size] : required
          path = File.join(base, normalized)
          candidates = [path]
          if slash = normalized.index('/')
            shard = normalized[0, slash]
            rest = normalized[slash + 1, normalized.size]
            shard_src = File.join(base, shard, "src")
            candidates << File.join(shard_src, rest)
            candidates << File.join(shard_src, shard, rest)
          else
            candidates << File.join(path, normalized)
            candidates << File.join(path, "src", normalized)
          end
          candidates
        end

        private def existing(path : String, extension : String) : String?
          path = "#{path}#{extension}" unless path.ends_with?(extension)
          expanded = File.expand_path(path)
          expanded if File.file?(expanded)
        end
      end
    end
  end
end
