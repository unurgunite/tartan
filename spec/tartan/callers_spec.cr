require "../spec_helper"

private def callers_fixture(name : String) : String
  File.expand_path("../fixtures/callers/#{name}", __DIR__)
end

private def callers_declarations : Tartan::Contracts::Declarations::Set
  Tartan::Contracts::Declarations.load(callers_fixture("declarations.json"))
end

describe Tartan::Callers do
  it "checks calls across files and separates proven, refuted and cutoff sites" do
    report = Tartan::Callers.analyze([callers_fixture("uses.rb"), callers_fixture("calc.rb")], callers_declarations)

    report.count("proven").should eq(1)
    report.count("refuted").should eq(1)
    report.count("cutoff").should eq(1)
    report.exit_code.should eq(1)

    sites = report.sites
    sites.map(&.caller).should eq(["Uses#good", "Uses#bad", "Uses#ambiguous"])
    good = sites.find!(&.caller.==("Uses#good"))
    good.callee.should eq("Calc#add")
    good.status.should eq("proven")
    bad = sites.find!(&.caller.==("Uses#bad"))
    bad.status.should eq("refuted")
    bad.reason.to_s.should contain("argument 0")
    bad.reason.to_s.should contain("witness")
    ambiguous = sites.find!(&.caller.==("Uses#ambiguous"))
    ambiguous.status.should eq("cutoff")
    ambiguous.reason.to_s.should contain("ambiguous")
  end

  it "writes deterministic text and json reports through the CLI" do
    output = IO::Memory.new
    error = IO::Memory.new
    code = Tartan::CLI.run(
      ["callers", "--declarations", callers_fixture("declarations.json"), "--format", "json", callers_fixture("uses.rb")],
      output,
      error,
    )
    code.should eq(1)
    error.to_s.should be_empty
    payload = JSON.parse(output.to_s)
    payload["schema_version"].should eq(1)
    payload["summary"]["refuted"].should eq(1)
    payload["call_sites"].as_a.size.should eq(3)

    text_output = IO::Memory.new
    text_error = IO::Memory.new
    text_code = Tartan::CLI.run(
      ["callers", "--declarations", callers_fixture("declarations.json"), callers_fixture("uses.rb")],
      text_output,
      text_error,
    )
    text_code.should eq(1)
    text_output.to_s.should contain("Uses#bad -> Calc#add: refuted")
    text_output.to_s.should contain("callers: 1 proven, 1 refuted, 1 cutoff")
  end

  it "cuts off what the caller does not know instead of refuting it" do
    declarations = Tartan::Contracts::Declarations.load(callers_fixture("generics.json"))
    report = Tartan::Callers.analyze([callers_fixture("generics.rb")], declarations)

    report.count("proven").should eq(2)
    report.count("refuted").should eq(0)
    report.count("cutoff").should eq(2)
    report.exit_code.should eq(0)

    sites = report.sites
    any_hash = sites.find!(&.caller.==("GenericsUses#any_hash"))
    any_hash.status.should eq("cutoff")
    any_hash.reason.to_s.should contain("cannot decide")
    nil_union = sites.find!(&.caller.==("GenericsUses#nil_union"))
    nil_union.status.should eq("cutoff")
    object_arg = sites.find!(&.caller.==("GenericsUses#object_arg"))
    object_arg.status.should eq("proven")
  end

  it "checks block arguments against the declared block type" do
    declarations = Tartan::Contracts::Declarations.load(callers_fixture("block_declarations.json"))
    report = Tartan::Callers.analyze([callers_fixture("block_uses.rb")], declarations)

    report.count("proven").should eq(3)
    report.count("refuted").should eq(3)
    report.count("cutoff").should eq(0)
    report.exit_code.should eq(1)

    sites = report.sites
    sites.find!(&.caller.==("Uses#good")).status.should eq("proven")
    sites.find!(&.caller.==("Uses#optional")).status.should eq("proven")
    sites.find!(&.caller.==("Uses#optional_block")).status.should eq("proven")

    bad = sites.find!(&.caller.==("Uses#bad"))
    bad.status.should eq("refuted")
    bad.reason.to_s.should contain("block argument")

    missing = sites.find!(&.caller.==("Uses#missing"))
    missing.status.should eq("refuted")
    missing.reason.to_s.should contain("block argument")
    missing.reason.to_s.should contain("witness")

    extra = sites.find!(&.caller.==("Uses#extra"))
    extra.status.should eq("refuted")
    extra.reason.to_s.should contain("declaration accepts no block")
  end

  it "rejects missing options and unknown formats" do
    output = IO::Memory.new
    error = IO::Memory.new
    Tartan::CLI.run(["callers", callers_fixture("uses.rb")], output, error).should eq(2)
    error.to_s.should contain("--declarations PATH is required")
    error.clear
    Tartan::CLI.run(
      ["callers", "--declarations", callers_fixture("declarations.json"), "--format", "xml", callers_fixture("uses.rb")],
      output,
      error,
    ).should eq(2)
    error.to_s.should contain("unknown format xml")
  end
end
