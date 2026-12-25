require "../spec_helper"

private def premise(name : String, type : Tartan::IR::Type, owner : String? = nil) : Tartan::Premises::Premise
  Tartan::Premises::Premise.new(name, type, owner, "#{owner || "<file>"}##{name}")
end

private def with_ruby_source(source : String, &)
  dir = File.join(Dir.tempdir, "tartan-premises-#{Process.pid}-#{Random.rand(1_000_000)}")
  path = File.join(dir, "sample.rb")
  Dir.mkdir(dir)
  File.write(path, source)
  yield path
ensure
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

private def runtime_ruby_available? : Bool
  !Process.find_executable("ruby").nil?
end

describe Tartan::Premises::Assertions do
  it "writes a check per typed premise and skips an untyped one" do
    script = Tartan::Premises::Assertions.script(
      "/tmp/sample.rb",
      [premise("MAX", Tartan::IR::Type::IntTy.new, "Calc"), premise("ANY", Tartan::IR::Type::Top.new)],
    )

    script.should contain(%(require "/tmp/sample.rb"))
    script.should contain(%(tartan_check(results, "Calc::MAX", ["Calc::MAX", "MAX"], ->(value) { value.is_a?(Integer) })))
    script.should_not contain("Calc::ANY")
  end

  it "tests a union as any member and an intersection as all of them" do
    union = Tartan::IR::Type::Union.new([Tartan::IR::Type::IntTy.new, Tartan::IR::Type::StringTy.new])
    intersection = Tartan::IR::Type::Intersection.new([Tartan::IR::Type::Nominal.new("A"), Tartan::IR::Type::Nominal.new("B")])

    Tartan::Premises::Assertions.predicate(union).should eq("(value.is_a?(Integer) || value.is_a?(String))")
    Tartan::Premises::Assertions.predicate(intersection).should eq(
      %((tartan_is_a?(value, "A") && tartan_is_a?(value, "B"))),
    )
  end

  it "says nothing about a union that contains top" do
    union = Tartan::IR::Type::Union.new([Tartan::IR::Type::IntTy.new, Tartan::IR::Type::Top.new])

    Tartan::Premises::Assertions.predicate(union).should be_nil
  end

  it "checks the elements of a parameterised collection" do
    array = Tartan::IR::Type::Nominal.new("Array", [Tartan::IR::Type::IntTy.new])
    hash = Tartan::IR::Type::Nominal.new("Hash", [Tartan::IR::Type::StringTy.new])

    Tartan::Premises::Assertions.predicate(array).should eq(
      %(tartan_is_a?(value, "Array") && value.all? { |item| item.is_a?(Integer) }),
    )
    Tartan::Premises::Assertions.predicate(hash).should eq(
      %(tartan_is_a?(value, "Hash") && value.values.all? { |item| item.is_a?(String) }),
    )
  end

  it "says nothing about the elements of an unparameterised collection" do
    array = Tartan::IR::Type::Nominal.new("Array")

    Tartan::Premises::Assertions.predicate(array).should eq(%(tartan_is_a?(value, "Array")))
  end

  it "names the Ruby test for every primitive" do
    assertions = Tartan::Premises::Assertions
    assertions.predicate(Tartan::IR::Type::NilTy.new).should eq("value.nil?")
    assertions.predicate(Tartan::IR::Type::BoolTy.new).should eq("(value == true || value == false)")
    assertions.predicate(Tartan::IR::Type::FloatTy.new).should eq("value.is_a?(Float)")
    assertions.predicate(Tartan::IR::Type::SymbolTy.new).should eq("value.is_a?(Symbol)")
    assertions.predicate(Tartan::IR::Type::Tuple.new([Tartan::IR::Type::IntTy.new])).should eq("value.is_a?(Array)")
  end
end

describe Tartan::Premises::Runner do
  it "holds a premise the value satisfies" do
    pending! "ruby is not on PATH" unless runtime_ruby_available?
    with_ruby_source("class Calc\n  MAX = 10\nend") do |path|
      report = Tartan::Premises::Runner.check(
        path, [premise("MAX", Tartan::IR::Type::IntTy.new, "Calc")], Process.find_executable("ruby").to_s,
      )

      report.status.should eq(0)
      report.violated.should be_empty
      report.checks.first.outcome.should eq(Tartan::Premises::Outcome::Held)
      report.checks.first.actual.should eq("Integer")
      report.checks.first.runtime_reads.should eq("10")
    end
  end

  it "reports a value that contradicts the premise" do
    pending! "ruby is not on PATH" unless runtime_ruby_available?
    with_ruby_source("class Calc\n  MAX = 10\nend") do |path|
      report = Tartan::Premises::Runner.check(
        path, [premise("MAX", Tartan::IR::Type::StringTy.new, "Calc")], Process.find_executable("ruby").to_s,
      )

      report.status.should eq(0)
      report.violated.map(&.premise.qualified).should eq(["Calc::MAX"])
      report.violated.first.actual.should eq("Integer")
    end
  end

  # The element type is the reason to parameterise a collection: a list of
  # strings where the frontend inferred integers is a counterexample.
  it "reports an element that contradicts the parameterised type" do
    pending! "ruby is not on PATH" unless runtime_ruby_available?
    with_ruby_source("class Calc\n  NUMS = [1, \"two\", 3]\nend") do |path|
      typed = Tartan::IR::Type::Nominal.new("Array", [Tartan::IR::Type::IntTy.new])
      report = Tartan::Premises::Runner.check(
        path, [premise("NUMS", typed, "Calc")], Process.find_executable("ruby").to_s,
      )

      report.violated.map(&.premise.qualified).should eq(["Calc::NUMS"])
      report.violated.first.actual.should eq("Array")
    end
  end

  it "separates a constant that is not there from one that is wrong" do
    pending! "ruby is not on PATH" unless runtime_ruby_available?
    with_ruby_source("class Calc\n  MAX = 10\nend") do |path|
      report = Tartan::Premises::Runner.check(
        path, [premise("MIN", Tartan::IR::Type::IntTy.new, "Calc")], Process.find_executable("ruby").to_s,
      )

      report.violated.should be_empty
      report.checks.first.outcome.should eq(Tartan::Premises::Outcome::Missing)
    end
  end

  it "gives up on a program that does not finish" do
    pending! "ruby is not on PATH" unless runtime_ruby_available?
    with_ruby_source("sleep 30") do |path|
      report = Tartan::Premises::Runner.check(
        path, [premise("MAX", Tartan::IR::Type::IntTy.new, "Calc")], Process.find_executable("ruby").to_s, 1.second,
      )

      report.status.should_not eq(0)
    end
  end

  it "reports a premise with no type as untyped instead of dropping it" do
    pending! "ruby is not on PATH" unless runtime_ruby_available?
    with_ruby_source("MAX = 10") do |path|
      report = Tartan::Premises::Runner.check(
        path, [premise("MAX", Tartan::IR::Type::Top.new)], Process.find_executable("ruby").to_s,
      )

      report.checks.first.outcome.should eq(Tartan::Premises::Outcome::Untyped)
    end
  end
end
