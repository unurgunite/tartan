require "../../spec_helper"

private def yjit_log(lines : Array(String)) : String
  lines.join("\n") + "\n"
end

private def yjit_audit_cli(args : Array(String)) : {Int32, String, String}
  output = IO::Memory.new
  error = IO::Memory.new
  code = Tartan::CLI.run(["yjit-audit", *args], output, error)
  {code, output.to_s, error.to_s}
end

describe Tartan::Frontends::YJIT do
  it "parses compile events with an index and a chain depth" do
    report = Tartan::Frontends::YJIT.audit_log(yjit_log([
      "1798471801.809599: grow@sample.rb:8 (index: 0)",
      "1798471801.810028: grow@sample.rb:8 (index: 5, chain_depth: 1)",
      "1798471801.810100: other@sample.rb:3 (index: 2)",
    ]))
    report.functions.map(&.name).should eq(["grow", "other"])
    report.blocks.size.should eq(3)
    report.compile_events.should eq(3)
    report.candidates.should be_empty
  end

  it "installs a context version for a second compile of the same block" do
    report = Tartan::Frontends::YJIT.audit_log(yjit_log([
      "1798471801.809599: grow@sample.rb:8 (index: 0)",
      "1798471801.810028: grow@sample.rb:8 (index: 0)",
      "1798471801.810100: grow@sample.rb:8 (index: 0, chain_depth: 1)",
    ]))
    report.candidates.should be_empty
    block = report.blocks.first
    block.compiles.should eq(3)
    block.versions.should eq(3)
    block.chained?.should be_true
  end

  it "reports a block compiled past the per-block version limit without invalidation" do
    lines = Array.new(6) { |i| "1798471801.81000#{i}: grow@sample.rb:8 (index: 0)" }
    report = Tartan::Frontends::YJIT.audit_log(yjit_log(lines))
    report.candidates.size.should eq(1)
    candidate = report.candidates.first
    candidate.kind.should eq("block_version")
    candidate.message.should contain("compiled 6 times without a modelled invalidation")
    candidate.message.should contain("4-version block limit")
    candidate.repro.should contain("--yjit-log=")
  end

  it "does not apply the version limit to chain-dependent compiles" do
    lines = Array.new(6) { |i| "1798471801.81000#{i}: grow@sample.rb:8 (index: 0, chain_depth: #{i + 1})" }
    report = Tartan::Frontends::YJIT.audit_log(yjit_log(lines))
    report.candidates.should be_empty
    report.blocks.first.chained?.should be_true
  end

  it "accepts a recompile after a modelled invalidation" do
    report = Tartan::Frontends::YJIT.audit_log(yjit_log([
      "1798471801.809599: grow@sample.rb:8 (index: 0)",
      "1798471801.810028: invalidate grow@sample.rb:8 (index: 0)",
      "1798471801.810100: grow@sample.rb:8 (index: 0)",
    ]))
    report.invalidations.should eq(1)
    report.candidates.should be_empty
    report.blocks.first.version.should eq(1)
    report.blocks.first.versions.should eq(1)
  end

  it "keeps side-exit samples in a separate list with counters" do
    report = Tartan::Frontends::YJIT.audit_log(yjit_log([
      "1798471801.809599: grow@sample.rb:8 (index: 0)",
      "1798471801.810028: side_exit grow@sample.rb:8 (index: 0) count: 3",
      "not a yjit log line",
    ]))
    report.side_exits.size.should eq(1)
    report.side_exits.first.count.should eq(3)
    report.side_exit_count.should eq(3)
    report.unparsed.should eq(1)
    report.candidates.map(&.kind).should eq(["side_exit"])
  end

  it "accepts an empty or clean log through yjit-audit" do
    File.tempfile("tartan-yjit", ".log") do |file|
      file.print yjit_log(["1798471801.809599: grow@sample.rb:8 (index: 0)"])
      file.flush
      code, output, error = yjit_audit_cli([file.path])
      code.should eq(0)
      error.should be_empty
      output.should contain("No YJIT audit candidates.")
      output.should contain("1 functions, 1 blocks")
    end
  end

  it "reports candidates as JSON with exit 1" do
    File.tempfile("tartan-yjit", ".log") do |file|
      file.print yjit_log(Array.new(5) { |i| "1798471801.81000#{i}: grow@sample.rb:8 (index: 0)" })
      file.flush
      code, output, error = yjit_audit_cli(["--format", "json", file.path])
      code.should eq(1)
      error.should be_empty
      json = JSON.parse(output)
      json["version"].as_i.should eq(1)
      json["blocks"].as_a.first["compiles"].as_i.should eq(5)
      json["blocks"].as_a.first["versions"].as_i.should eq(5)
      json["candidates"].as_a.first["kind"].as_s.should eq("block_version")
    end
  end

  it "treats an empty log as clean" do
    File.tempfile("tartan-yjit", ".log") do |file|
      file.print ""
      file.flush
      code, output, _ = yjit_audit_cli([file.path])
      code.should eq(0)
      output.should contain("0 functions, 0 blocks")
    end
  end

  it "exits 2 on a missing log or an unknown option" do
    code, _, error = yjit_audit_cli(["/nonexistent/tartan-yjit.log"])
    code.should eq(2)
    error.should contain("cannot read")

    code, _, error = yjit_audit_cli(["--bogus"])
    code.should eq(2)
    error.should contain("unknown option")
  end
end
