require "../../spec_helper"

private def with_fake_lake(script : String, &)
  dir = File.join(Dir.tempdir, "tartan-lake-#{Process.pid}-#{Random.rand(1_000_000)}")
  path = File.join(dir, "lake")
  Dir.mkdir(dir)
  File.write(path, script)
  File.chmod(path, 0o755)
  yield path
ensure
  File.delete(path) if path && File.exists?(path)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

describe Tartan::Diagnostics::LeanRunner do
  it "kills a compiler that overruns its deadline instead of waiting for it" do
    with_fake_lake("#!/bin/sh\nsleep 30\n") do |lake|
      started = Time.instant
      result = Tartan::Diagnostics::LeanRunner.run(lake, "Module.lean", Dir.tempdir, 1.second)

      result.success?.should be_false
      result.exit_code.should eq(137)
      (Time.instant - started).should be < 10.seconds
    end
  end

  it "keeps the daemon's environment out of the compiler process" do
    with_fake_lake("#!/bin/sh\nenv\n") do |lake|
      ENV["TARTAN_TEST_SECRET"] = "leak"
      begin
        result = Tartan::Diagnostics::LeanRunner.run(lake, "Module.lean", Dir.tempdir, 5.seconds)

        result.output.should_not contain("TARTAN_TEST_SECRET")
        result.output.should contain("LC_ALL=C")
      ensure
        ENV.delete("TARTAN_TEST_SECRET")
      end
    end
  end

  it "reads the memory cap from the environment with a safe default" do
    previous = ENV["TARTAN_LEAN_MEMORY_MB"]?
    begin
      {nil => 4096, "not-a-number" => 4096, "-1" => 4096, "0" => nil, "256" => 256}.each do |raw, expected|
        if raw
          ENV["TARTAN_LEAN_MEMORY_MB"] = raw
        else
          ENV.delete("TARTAN_LEAN_MEMORY_MB")
        end

        Tartan::Diagnostics::LeanRunner.memory_limit_mb.should eq(expected)
      end
    ensure
      if previous
        ENV["TARTAN_LEAN_MEMORY_MB"] = previous
      else
        ENV.delete("TARTAN_LEAN_MEMORY_MB")
      end
    end
  end

  it "passes the memory cap to Lean and omits it when disabled" do
    with_fake_lake("#!/bin/sh\nprintf '%s\\n' \"$@\"\n") do |lake|
      ENV["TARTAN_LEAN_MEMORY_MB"] = "256"
      result = Tartan::Diagnostics::LeanRunner.run(lake, "Module.lean", Dir.tempdir, 5.seconds)
      result.output.lines.should eq(["env", "lean", "--memory=256", "Module.lean"])

      ENV["TARTAN_LEAN_MEMORY_MB"] = "0"
      result = Tartan::Diagnostics::LeanRunner.run(lake, "Module.lean", Dir.tempdir, 5.seconds)
      result.output.lines.should eq(["env", "lean", "Module.lean"])
    ensure
      ENV.delete("TARTAN_LEAN_MEMORY_MB")
    end
  end
end
