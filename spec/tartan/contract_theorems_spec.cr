require "../spec_helper"

# Links `contracts/ruby/theorems.json` to the Lean theorems that prove each
# contract, and fails when a proof names a theorem that is no longer stated,
# when its claim is no longer audited, or when a contract has neither a proof
# nor an explicit trust classification.
private ROOT = File.expand_path("../..", __DIR__)

private def proof_problems(proof : JSON::Any, core : Tartan::Contracts::Registry,
                           lean_source : String, claims_source : String,
                           audited : String) : Array(String)
  problems = [] of String
  receiver = proof["receiver"].as_s
  method = proof["method"].as_s
  arity = proof["arity"].as_i64
  problems << "proof for #{receiver}##{method}/#{arity} has no contract entry" unless core.lookup(receiver, method, arity.to_i32)
  theorem = proof["theorem"].as_s
  short = theorem.split('.').last
  problems << "theorem #{theorem} is not stated in CRuby.lean" unless lean_source.includes?("theorem #{short}")
  claim = proof["claim"].as_s
  problems << "claim #{claim} is not stated in Claims.lean" unless claims_source.includes?("def #{claim} : Prop")
  problems << "claim #{claim} is not proved by its theorem" unless claims_source.includes?("theorem #{claim}_holds : #{claim}")
  problems << "theorem #{short} is not audited" unless audited.lines.includes?(short)
  problems
end

private def theorem_problems(core : Tartan::Contracts::Registry, manifest : JSON::Any,
                             lean_source : String, claims_source : String,
                             audited : String) : Array(String)
  problems = [] of String
  keys = Set(Tuple(String, String, Int64)).new
  manifest["proofs"].as_a.each do |proof|
    problems.concat(proof_problems(proof, core, lean_source, claims_source, audited))
    keys << {proof["receiver"].as_s, proof["method"].as_s, proof["arity"].as_i64}
  end
  core.entries.each do |entry|
    next if keys.includes?({entry.receiver, entry.method, entry.arity.to_i64})
    problems << "#{entry.receiver}##{entry.method}/#{entry.arity} is neither proved nor classified (#{entry.trust})" unless {"axiom_tcb", "hypothesis", "manual"}.includes?(entry.trust)
  end
  problems
end

private def repo_text(path : String) : String
  File.read(File.join(ROOT, path))
end

private def core_registry : Tartan::Contracts::Registry
  Tartan::Contracts::Loader.load(File.join(ROOT, "contracts/ruby/core.json"))
end

describe "ruby contract theorems" do
  it "links every proved contract to an audited theorem" do
    registry = core_registry
    manifest = JSON.parse(repo_text("contracts/ruby/theorems.json"))
    problems = theorem_problems(
      registry, manifest,
      repo_text("lean/Tartan/CRuby.lean"),
      repo_text("lean/Tartan/Tests/Claims.lean"),
      repo_text("scripts/audited_theorems.txt"))
    problems.should be_empty
    manifest["proofs"].as_a.size.should be >= 3
  end

  it "fails when a proved theorem disappears or is no longer audited" do
    registry = core_registry
    manifest = JSON.parse(repo_text("contracts/ruby/theorems.json"))
    lean_source = repo_text("lean/Tartan/CRuby.lean")
    claims = repo_text("lean/Tartan/Tests/Claims.lean")
    audited = repo_text("scripts/audited_theorems.txt")

    theorem_problems(registry, manifest, lean_source, claims, audited).should be_empty

    weakened = lean_source.sub("theorem int_add_contract (a b : VALUE)", "theorem renamed_contract (a b : VALUE)")
    theorem_problems(registry, manifest, weakened, claims, audited).should_not be_empty

    unaudited = audited.sub("int_add_contract\n", "")
    theorem_problems(registry, manifest, lean_source, claims, unaudited).should_not be_empty
  end

  it "requires every other contract to carry an explicit trust class" do
    entry = Tartan::Contracts::Entry.new(
      "Int", "-", 1, ["other"], Tartan::IR::Type::IntTy.new, Tartan::IR::Purity::Pure,
      "unclassified")
    registry = Tartan::Contracts::Registry.new("ruby", "0.1.2", "ruby >= 3.0", [entry])
    problems = theorem_problems(
      registry, JSON.parse(%({"schema_version":1,"namespace":"ruby","proofs":[]})),
      repo_text("lean/Tartan/CRuby.lean"),
      repo_text("lean/Tartan/Tests/Claims.lean"),
      repo_text("scripts/audited_theorems.txt"))
    problems.should eq(["Int#-/1 is neither proved nor classified (unclassified)"])
  end
end
