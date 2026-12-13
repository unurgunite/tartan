require "../spec_helper"

private def contracts_registry
  Tartan::Contracts.default
end

describe Tartan::Contracts::Registry do
  it "loads the manifest and indexes every entry" do
    registry = contracts_registry
    registry.namespace.should eq("crystal")
    registry.size.should be > 0
    registry.contract_set_version.should_not be_empty
  end

  it "looks a contract up by receiver, method and arity" do
    entry = contracts_registry.lookup("Int", "+", 1).as(Tartan::Contracts::Entry)
    entry.return_type.to_lean.should eq("Tartan.Ty.intTy")
    entry.purity.should eq(Tartan::IR::Purity::Pure)
    contracts_registry.lookup("Int", "+", 2).should be_nil
  end

  it "resolves a string method result" do
    entry = contracts_registry.lookup("String", "upcase", 0).as(Tartan::Contracts::Entry)
    entry.return_type.should eq(Tartan::IR::Type::StringTy.new)
  end

  # Ruby spells its string and array predicates differently from Crystal
  # (`include?` rather than `includes?`), so the Ruby manifest has to carry the
  # spelling the code actually calls.
  it "answers for the Ruby spellings a Ruby file calls" do
    registry = Tartan::Contracts.ruby

    registry.lookup("Array", "any?", 0).as(Tartan::Contracts::Entry).return_type
      .should eq(Tartan::IR::Type::BoolTy.new)
    registry.lookup("Array", "include?", 1).as(Tartan::Contracts::Entry).return_type
      .should eq(Tartan::IR::Type::BoolTy.new)
    registry.lookup("String", "match?", 1).as(Tartan::Contracts::Entry).return_type
      .should eq(Tartan::IR::Type::BoolTy.new)
  end

  it "computes a stable digest regardless of entry order" do
    registry = contracts_registry
    reversed = Tartan::Contracts::Registry.new(
      registry.namespace,
      registry.contract_set_version,
      registry.target_runtime,
      registry.entries.reverse,
    )
    reversed.contracts_sha256.should eq(registry.contracts_sha256)
    registry.contracts_sha256.should match(/\A[0-9a-f]{64}\z/)
  end

  it "gives every contract a stable hypothesis id" do
    id = contracts_registry.lookup("Int", "+", 1).as(Tartan::Contracts::Entry).hypothesis_id
    id.should start_with("hyp:sha256:")
    id.should eq(contracts_registry.lookup("Int", "+", 1).as(Tartan::Contracts::Entry).hypothesis_id)
  end

  it "fails loudly when TARTAN_CONTRACTS points at a missing file" do
    original = ENV["TARTAN_CONTRACTS"]?
    ENV["TARTAN_CONTRACTS"] = "/nonexistent/contracts.json"
    Tartan::Contracts.reset!
    expect_raises(Tartan::Contracts::Error, /not found at/) do
      Tartan::Contracts.default
    end
  ensure
    if original
      ENV["TARTAN_CONTRACTS"] = original
    else
      ENV.delete("TARTAN_CONTRACTS")
    end
    Tartan::Contracts.reset!
  end

  it "raises a contract error for a missing manifest" do
    expect_raises(Tartan::Contracts::Error, /cannot load contract manifest/) do
      Tartan::Contracts::Loader.load("/nonexistent/contracts.json")
    end
  end

  it "parses unions and generics in the contract type language" do
    union = Tartan::Contracts::TypeParser.parse("String | Nil").as(Tartan::IR::Type::Union)
    union.members.map(&.to_lean).should eq(["Tartan.Ty.nilTy", "Tartan.Ty.stringTy"])
    Tartan::Contracts::TypeParser.parse("Array(Int)").should eq(
      Tartan::IR::Type::Nominal.new("Array", [Tartan::IR::Type::IntTy.new]),
    )
  end
end

private def contracts_translate(source : String)
  Tartan::Frontends::Crystal::Frontend.translate(source, "sample.cr")
end

describe "declarative contracts in the Crystal frontend" do
  it "infers a receiver call from the contract set" do
    result = contracts_translate("def f(x : String) : String\n  x.upcase\nend")
    result.cutoffs.should be_empty
    result.methods.first.return_type.should eq(Tartan::IR::Type::StringTy.new)
  end

  it "records a missing contract as a premise instead of a hardcoded guess" do
    result = contracts_translate("def f(x : String) : String\n  x.frobnicate\nend")
    result.cutoffs.should be_empty
    result.methods.first.hypotheses.size.should eq(1)
    result.methods.first.hypotheses.first.provider.should eq("crystal")
  end

  it "keeps a hypothesis-trust contract open as a premise" do
    dir = File.join(Dir.tempdir, "tartan-contracts-#{Process.pid}-#{Random.rand(1_000_000)}")
    Dir.mkdir(dir)
    path = File.join(dir, "core.json")
    File.write(path, <<-JSON)
      {"schema_version":1,"namespace":"crystal","contract_set_version":"test",
       "target_runtime":"crystal","entries":[
         {"receiver":"String","method":"frobnicate","arity":0,"params":[],
          "return_type":"String","purity":"pure","trust":"hypothesis"}]}
      JSON
    registry = Tartan::Contracts::Loader.load(path)
    result = Tartan::Frontends::Crystal::Frontend.translate(
      "def f(x : String) : String\n  x.frobnicate\nend",
      "sample.cr",
      registry,
    )
    method = result.methods.first

    result.cutoffs.should be_empty
    method.hypotheses.size.should eq(1)
    method.hypotheses.first.lean_prop.should contain("Tartan.Ty.stringTy")
    method.return_type.should eq(Tartan::IR::Type::StringTy.new)
  ensure
    File.delete(path) if path && File.exists?(path)
    Dir.delete(dir) if dir && Dir.exists?(dir)
  end

  it "resolves the element type of an array accessor structurally" do
    result = contracts_translate("def f(xs : Array(String)) : String?\n  xs.first\nend")
    result.cutoffs.should be_empty
    result.methods.first.return_type.should eq(
      Tartan::IR::Type::Union.new([Tartan::IR::Type::StringTy.new, Tartan::IR::Type::NilTy.new]),
    )
  end
end

describe "language contract manifests" do
  # The two manifests share the primitive entries and differ in spelling: Ruby
  # calls `include?` where Crystal calls `includes?`, so each manifest carries
  # the name its own code uses and neither can be kept as a copy of the other.
  it "keeps every claim the Crystal manifest makes and answers it the same way" do
    crystal = Tartan::Contracts::Loader.load("contracts/crystal/core.json")
    ruby = Tartan::Contracts.ruby
    ruby.namespace.should eq("ruby")
    key = ->(entry : Tartan::Contracts::Entry) { "#{entry.receiver}.#{entry.method}/#{entry.arity}" }

    (crystal.entries.map(&key) - ruby.entries.map(&key)).should be_empty
    crystal.entries.each do |entry|
      twin = ruby.lookup(entry.receiver, entry.method, entry.arity)
      next unless twin
      twin.return_type.should eq(entry.return_type)
      twin.purity.should eq(entry.purity)
    end
  end

  it "lists no signature twice" do
    [Tartan::Contracts.default, Tartan::Contracts.ruby].each do |registry|
      key = ->(entry : Tartan::Contracts::Entry) { "#{entry.receiver}.#{entry.method}/#{entry.arity}" }
      keys = registry.entries.map(&key)
      keys.sort!.uniq.should eq(keys)
    end
  end
end
