require "../spec_helper"
require "file_utils"

private def with_limit_env(name : String, value : String?, &)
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

private def limit_method(name : String = "limit") : Tartan::IR::Method
  Tartan::IR::Method.new(
    name,
    [Tartan::IR::Parameter.new("x", Tartan::IR::Type::IntTy.new)],
    Tartan::IR::Type::IntTy.new,
    Tartan::IR::Literal.new(1),
  )
end

private def with_limit_workspace(&)
  dir = File.join(Dir.tempdir, "tartan-limits-#{Process.pid}-#{Random.rand(1_000_000)}")
  Dir.mkdir(dir)
  File.write(File.join(dir, "lakefile.lean"), "import Tartan\n")
  yield dir
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

describe Tartan::Limits do
  it "reads each limit from the environment with a safe default" do
    with_limit_env("TARTAN_MAX_IR_NODES", nil) do
      Tartan::Limits.max_ir_nodes.should eq(Tartan::Limits::DEFAULT_MAX_IR_NODES)
    end
    with_limit_env("TARTAN_MAX_IR_NODES", "not-a-number") do
      Tartan::Limits.max_ir_nodes.should eq(Tartan::Limits::DEFAULT_MAX_IR_NODES)
    end
    with_limit_env("TARTAN_MAX_IR_NODES", "-5") do
      Tartan::Limits.max_ir_nodes.should eq(Tartan::Limits::DEFAULT_MAX_IR_NODES)
    end
    with_limit_env("TARTAN_MAX_IR_NODES", "0") do
      Tartan::Limits.max_ir_nodes.should be_nil
    end
    with_limit_env("TARTAN_MAX_IR_NODES", "12") do
      Tartan::Limits.max_ir_nodes.should eq(12_i64)
    end
  end

  it "reads the batch byte budget separately from one proof's budget" do
    with_limit_env("TARTAN_MAX_BATCH_BYTES", nil) do
      Tartan::Limits.max_batch_bytes.should eq(Tartan::Limits::DEFAULT_MAX_BATCH_BYTES)
    end
    with_limit_env("TARTAN_MAX_BATCH_BYTES", "0") do
      Tartan::Limits.max_batch_bytes.should be_nil
    end
    with_limit_env("TARTAN_MAX_BATCH_BYTES", "12") do
      Tartan::Limits.max_batch_bytes.should eq(12_i64)
    end
  end
end

describe Tartan::IR::Size do
  it "counts expression nodes" do
    one = Tartan::IR::Literal.new(1)
    two = Tartan::IR::Literal.new(2)
    seq = Tartan::IR::Seq.new([one, two])

    Tartan::IR::Size.nodes(seq).should eq(3_i64)
    Tartan::IR::Size.method_nodes(limit_method).should eq(2_i64)
  end
end

describe "resource limits during verification" do
  it "cuts off a method whose IR exceeds the node budget" do
    with_limit_env("TARTAN_MAX_IR_NODES", "1") do
      report = Tartan::Diagnostics::Verifier.verify(limit_method, "lake-does-not-exist", ".")

      report.verdict.should eq(Tartan::Diagnostics::Verdict::Cutoff)
      report.diagnostics.first.code.should eq("tartan.search_limit_exceeded")
      report.diagnostics.first.message.should contain("limit is 1")
    end
  end

  it "cuts off a method whose emitted module exceeds the proof byte budget" do
    with_limit_env("TARTAN_NO_CACHE", "1") do
      with_limit_env("TARTAN_MAX_PROOF_BYTES", "1") do
        with_limit_workspace do |workspace|
          lake = File.join(workspace, "lake")
          log = File.join(workspace, "lake.log")
          File.write(lake, "#!/bin/sh\necho ran > #{log}\n")
          File.chmod(lake, 0o755)

          report = Tartan::Diagnostics::Verifier.verify(limit_method, lake, workspace)

          report.verdict.should eq(Tartan::Diagnostics::Verdict::Cutoff)
          report.diagnostics.first.message.should contain("limit is 1")
          File.exists?(log).should be_false
        end
      end
    end
  end

  it "refuses to spawn Lean for an oversized module file" do
    with_limit_workspace do |workspace|
      lake = File.join(workspace, "lake")
      log = File.join(workspace, "lake.log")
      module_path = File.join(workspace, "Module.lean")
      File.write(lake, "#!/bin/sh\necho ran > #{log}\n")
      File.chmod(lake, 0o755)
      File.write(module_path, "import Tartan\n" * 100)

      with_limit_env("TARTAN_MAX_PROOF_BYTES", "10") do
        result = Tartan::Diagnostics::LeanRunner.run(lake, module_path, workspace, 5.seconds)

        result.success?.should be_false
        result.error.should contain("limit is 10")
        File.exists?(log).should be_false
      end
    end
  end

  it "cuts off an oversized method before building a batch" do
    with_limit_env("TARTAN_NO_CACHE", "1") do
      with_limit_env("TARTAN_MAX_IR_NODES", "1") do
        entries = Tartan::Coverage::BatchVerifier.new("lake-does-not-exist").verify(
          "sample.cr",
          [limit_method],
          [] of Tartan::IR::CutoffEvent,
        )

        entries.size.should eq(1)
        entries.first.verdict.should eq("cutoff")
        entries.first.cutoff_reason.should eq("cutoff.search_limit_exceeded")
      end
    end
  end
end
