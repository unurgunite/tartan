require "../spec_helper"

describe "ZJIT fixture model cases" do
  it "has a Lean model theorem for every corpus/jit fixture" do
    root = File.expand_path("../..", __DIR__)
    lean = File.read(File.join(root, "lean/Tartan/Tests/ZjitFixtures.lean"), encoding: "UTF-8")
    stems = Dir.glob(File.join(root, "corpus/jit/*.rb")).map { |path| File.basename(path, ".rb") }
    stems.sort!
    stems.should_not be_empty
    missing = stems.reject { |stem| lean.matches?(/\btheorem\s+fixture_#{Regex.escape(stem)}\b/) }
    missing.should be_empty
  end
end
