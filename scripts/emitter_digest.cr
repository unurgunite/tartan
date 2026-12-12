# Prints the digest of every source file that writes the Lean module, for
# src/tartan/cache.cr to embed at compile time.
#
# This exists so the proof cache cannot answer for an emitter that no longer
# exists, without anyone remembering to bump a constant.  Every file in the
# directory is covered, so a new one is included the moment it is added.
require "digest/sha256"

root = File.join(__DIR__, "..", "src", "tartan", "backends", "lean4")
digest = Digest::SHA256.new
Dir.glob(File.join(root, "*.cr")).sort.each do |path|
  digest.update(File.basename(path))
  digest.update(File.read(path))
end
print digest.final.hexstring
