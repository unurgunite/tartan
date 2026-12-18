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
end
