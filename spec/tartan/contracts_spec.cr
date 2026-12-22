require "../spec_helper"
require "file_utils"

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
    registry.lookup("String", "include?", 1).as(Tartan::Contracts::Entry).return_type
      .should eq(Tartan::IR::Type::BoolTy.new)
    registry.lookup("String", "start_with?", 1).as(Tartan::Contracts::Entry).return_type
      .should eq(Tartan::IR::Type::BoolTy.new)
    registry.lookup("String", "end_with?", 1).as(Tartan::Contracts::Entry).return_type
      .should eq(Tartan::IR::Type::BoolTy.new)
    registry.lookup("String", "match?", 1).as(Tartan::Contracts::Entry).return_type
      .should eq(Tartan::IR::Type::BoolTy.new)
  end

  # Ruby answers an Integer, so a claim of Float here would be a false one.
  it "keeps the Ruby answer where it differs from the Crystal one" do
    registry = Tartan::Contracts.ruby

    registry.lookup("Float", "ceil", 0).as(Tartan::Contracts::Entry).return_type
      .should eq(Tartan::IR::Type::IntTy.new)
    registry.lookup("Float", "floor", 0).as(Tartan::Contracts::Entry).return_type
      .should eq(Tartan::IR::Type::IntTy.new)
  end

  # Ruby answers Complex for a negative base with a fractional exponent, Rational
  # for a negative exponent, and Float when an integer exponent floods the result.
  it "keeps the Ruby power results as unions" do
    registry = Tartan::Contracts.ruby

    registry.lookup("Int", "**", 1).as(Tartan::Contracts::Entry).return_type
      .should eq(Tartan::Contracts::TypeParser.parse("Int | Rational | Float"))
    registry.lookup("Float", "**", 1).as(Tartan::Contracts::Entry).return_type
      .should eq(Tartan::Contracts::TypeParser.parse("Float | Complex"))
  end

  # String#include? rejects a Regexp and non-string objects, and String#match?
  # takes a Regexp or a String pattern, not any object.
  it "names the arguments the Ruby String predicates accept" do
    registry = Tartan::Contracts.ruby

    registry.lookup("String", "include?", 1).as(Tartan::Contracts::Entry).params
      .should eq(["String"])
    registry.lookup("String", "match?", 1).as(Tartan::Contracts::Entry).params
      .should eq(["String | Regexp"])
    registry.lookup("String", "start_with?", 1).as(Tartan::Contracts::Entry).params
      .should eq(["String | Regexp"])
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
  # The two manifests are not copies of each other.  Ruby calls `String#include?`
  # where Crystal calls `includes?`, and Ruby's `Float#ceil` answers an Integer
  # where Crystal's answers a Float: each table names what its own language does.
  it "keeps the Crystal-only spellings out of the Ruby manifest" do
    ruby = Tartan::Contracts.ruby
    ruby.namespace.should eq("ruby")
    crystal_only = {
      "String" => ["includes?", "starts_with?", "ends_with?"],
      "Int"    => ["//"],
      "Float"  => ["//"],
    }
    crystal_only.each do |receiver, methods|
      methods.each do |method|
        named = ruby.entries.select { |entry| entry.receiver == receiver && entry.method == method }
        named.should be_empty
      end
    end
  end

  # Crystal answers `Int#/` with a Float, and `has_key?` rather than `key?`.
  # Both were once copied from the Ruby table, so neither claim is about Crystal.
  it "keeps the Crystal table to the methods Crystal answers" do
    crystal = Tartan::Contracts.default
    answers = ->(receiver : String, method : String, arity : Int32) do
      crystal.lookup(receiver, method, arity).try(&.return_type)
    end
    answers.call("Int", "/", 1).should eq(Tartan::IR::Type::FloatTy.new)
    answers.call("Hash", "key?", 1).should be_nil
    answers.call("Hash", "has_key?", 1).should eq(Tartan::IR::Type::BoolTy.new)
    answers.call("String", "count", 0).should be_nil
    answers.call("String", "count", 1).should eq(Tartan::IR::Type::IntTy.new)
  end

  it "lists one signature once and states the arity it takes" do
    [Tartan::Contracts.default, Tartan::Contracts.ruby].each do |registry|
      key = ->(entry : Tartan::Contracts::Entry) { "#{entry.receiver}.#{entry.method}/#{entry.arity}" }
      keys = registry.entries.map(&key)
      keys.sort!.uniq.should eq(keys)
      registry.entries.each { |entry| entry.params.size.should eq(entry.arity) }
    end
  end
end

private def with_contract_env(name : String, value : String?, &)
  original = ENV[name]?
  if value
    ENV[name] = value
  else
    ENV.delete(name)
  end
  yield
ensure
  if original
    ENV[name] = original
  else
    ENV.delete(name)
  end
end

private def with_contract_manifest(entries : String, &)
  dir = File.join(Dir.tempdir, "tartan-contracts-validation-#{Process.pid}-#{Random.rand(1_000_000)}")
  Dir.mkdir(dir)
  path = File.join(dir, "core.json")
  File.write(path, <<-JSON)
    {"schema_version":1,"namespace":"crystal","contract_set_version":"test",
     "target_runtime":"crystal","entries":[#{entries}]}
    JSON
  yield path
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

private def contract_entry(receiver : String = "String", method : String = "frobnicate", arity : Int32 = 0, params : String = "", return_type : String = "String") : String
  %({"receiver":"#{receiver}","method":"#{method}","arity":#{arity},"params":[#{params}],"return_type":"#{return_type}","purity":"pure","trust":"axiom_tcb"})
end

describe "contract manifest validation" do
  it "rejects a manifest larger than the import byte limit" do
    with_contract_env("TARTAN_MAX_IMPORT_BYTES", "32") do
      with_contract_manifest(contract_entry) do |path|
        expect_raises(Tartan::Contracts::Error, /limit is 32/) do
          Tartan::Contracts::Loader.load(path)
        end
      end
    end
  end

  it "rejects more entries than the import entry limit" do
    with_contract_env("TARTAN_MAX_IMPORT_ENTRIES", "1") do
      with_contract_manifest("#{contract_entry(method: "one")}, #{contract_entry(method: "two")}") do |path|
        expect_raises(Tartan::Contracts::Error, /has 2 entries, limit is 1/) do
          Tartan::Contracts::Loader.load(path)
        end
      end
    end
  end

  it "rejects duplicate contract keys" do
    with_contract_manifest("#{contract_entry}, #{contract_entry}") do |path|
      expect_raises(Tartan::Contracts::Error, /duplicate contract String#frobnicate\/0/) do
        Tartan::Contracts::Loader.load(path)
      end
    end
  end

  it "rejects an arity that disagrees with the parameter list" do
    with_contract_manifest(contract_entry(arity: 1)) do |path|
      expect_raises(Tartan::Contracts::Error, /lists 0 parameter names for arity 1/) do
        Tartan::Contracts::Loader.load(path)
      end
    end
  end

  it "rejects deeply nested type text" do
    with_contract_env("TARTAN_MAX_TYPE_DEPTH", "2") do
      with_contract_manifest(contract_entry(return_type: "Array(Array(Array(Int)))")) do |path|
        expect_raises(Tartan::Contracts::Error, /type nesting exceeds 2 levels/) do
          Tartan::Contracts::Loader.load(path)
        end
      end
    end
  end
end
