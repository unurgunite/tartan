require "../spec_helper"
require "file_utils"

private def tartan_cache_method(label : String = "a") : Tartan::IR::Method
  Tartan::IR::Method.new(
    "label",
    [] of Tartan::IR::Parameter,
    Tartan::IR::Type::StringTy.new,
    Tartan::IR::Literal.new(label),
  )
end

private def tartan_with_cache_dir(&)
  previous = ENV["TARTAN_CACHE_DIR"]?
  path = File.tempname("tartan-cache")
  Dir.mkdir_p(path)
  ENV["TARTAN_CACHE_DIR"] = path
  begin
    yield path
  ensure
    ENV.delete("TARTAN_CACHE_DIR")
    ENV["TARTAN_CACHE_DIR"] = previous if previous
    FileUtils.rm_rf(path)
  end
end

private def tartan_with_cache_disabled(&)
  previous = ENV["TARTAN_NO_CACHE"]?
  ENV["TARTAN_NO_CACHE"] = "1"
  begin
    yield
  ensure
    ENV.delete("TARTAN_NO_CACHE")
    ENV["TARTAN_NO_CACHE"] = previous if previous
  end
end

private def tartan_fake_lake(counter : String, code : Int32 = 0) : String
  dir = File.tempname("tartan-lake")
  Dir.mkdir_p(dir)
  path = File.join(dir, "lake")
  File.write(path, "#!/bin/sh\necho run >> #{counter}\nexit #{code}\n")
  File.chmod(path, 0o755)
  path
end

# A lake that cannot find the Tartan library, which is what a checkout without a
# built `lean/.lake` looks like.
private def tartan_broken_lake(counter : String) : String
  dir = File.tempname("tartan-lake")
  Dir.mkdir_p(dir)
  path = File.join(dir, "lake")
  File.write(
    path,
    "#!/bin/sh\necho run >> #{counter}\n" \
    "echo \"x.lean:1:0: error: unknown module prefix 'Tartan'\" >&2\nexit 1\n",
  )
  File.chmod(path, 0o755)
  path
end

private def tartan_runs(counter : String) : Int32
  return 0 unless File.exists?(counter)
  File.read(counter).lines.size
end

# A workspace whose Lean libraries are built, which is the fact that makes a
# verdict worth keeping.
private def tartan_built_workspace(&)
  root = File.tempname("tartan-workspace")
  olean = File.join(root, ".lake", "build", "lib", "lean", "Tartan.olean")
  Dir.mkdir_p(File.dirname(olean))
  File.write(olean, "")
  File.write(File.join(root, "lakefile.lean"), "")
  begin
    yield root
  ensure
    FileUtils.rm_rf(root)
  end
end

private def tartan_cache_report(code : String = "lean.error") : Tartan::Diagnostics::Report
  Tartan::Diagnostics::Report.new(
    [Tartan::Diagnostics::Diagnostic.new(code, "error", "nope", "a.rb", 1, 2)] of Tartan::Diagnostics::Diagnostic,
  )
end

describe Tartan::Cache do
  it "round-trips a report" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        method = tartan_cache_method
        key = Tartan::Cache.key(method, ".", "lake")
        report = Tartan::Diagnostics::Report.new(
          [Tartan::Diagnostics::Diagnostic.new("lean.error", "error", "nope", "a.rb", 1, 2)] of Tartan::Diagnostics::Diagnostic,
          [Tartan::IR::Hypothesis.new("ruby", "helper", "helper -> Tartan.Ty.intTy", "Tartan.CallTyping \"helper\" (Tartan.Ty.intTy)")],
        )
        Tartan::Cache.store(key, report, workspace)

        cached = Tartan::Cache.fetch(key).as(Tartan::Diagnostics::Report)
        cached.verdict.should eq(report.verdict)
        cached.diagnostics.map(&.code).should eq(["lean.error"])
        cached.diagnostics.first.file.should eq("a.rb")
        cached.hypotheses.map(&.lean_prop).should eq(["Tartan.CallTyping \"helper\" (Tartan.Ty.intTy)"])
        File.info(File.dirname(File.join(Tartan::Cache.dir, key[0, 2], "#{key}.json"))).permissions.value.should eq(0o700)
      end
    end
  end

  it "answers a different key for a different method" do
    left = Tartan::Cache.key(tartan_cache_method, ".", "lake")
    right = Tartan::Cache.key(tartan_cache_method("b"), ".", "lake")

    left.should_not eq(right)
  end

  it "answers a different key when the emitter changed" do
    method = tartan_cache_method
    before = Tartan::Cache.key(method, ".", "lake")

    begin
      Tartan::Cache.emitter_digest = "0" * 64
      Tartan::Cache.key(method, ".", "lake").should_not eq(before)
    ensure
      Tartan::Cache.emitter_digest = nil
    end
  end

  it "digests the emitter sources it was built from" do
    Tartan::Cache.emitter_digest.should match(/\A[0-9a-f]{64}\z/)
  end

  it "covers every file that writes a module" do
    root = File.join("src", "tartan", "backends", "lean4")
    digest = Digest::SHA256.new
    Dir.glob(File.join(root, "*.cr")).sort.each do |path|
      digest.update(File.basename(path))
      digest.update(File.read(path))
    end

    Tartan::Cache.emitter_digest.should eq(digest.final.hexstring)
  end

  it "answers a different key for a different core" do
    digests = {"one" => "theorem t : True := trivial\n", "two" => "theorem t : False := trivial\n"}.map do |_name, source|
      root = File.tempname("tartan-project")
      Dir.mkdir_p(File.join(root, "lean", "Tartan"))
      File.write(File.join(root, "lean", "Tartan", "Types.lean"), source)
      digest = Tartan::Cache.core_digest(root)
      FileUtils.rm_rf(root)
      digest
    end

    digests.uniq.size.should eq(2)
    digests.should_not contain("none")
  end

  it "treats an unreadable entry as a miss" do
    tartan_with_cache_dir do |dir|
      key = Tartan::Cache.key(tartan_cache_method, ".", "lake")
      path = File.join(dir, key[0, 2], "#{key}.json")
      Dir.mkdir_p(File.dirname(path))
      File.write(path, "{not json")

      Tartan::Cache.fetch(key).should be_nil
    end
  end

  it "does not start Lean twice for the same method" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        counter = File.tempname("tartan-runs")
        lake = tartan_fake_lake(counter)
        method = tartan_cache_method

        Tartan::Diagnostics::Verifier.verify(method, lake, workspace)
        Tartan::Diagnostics::Verifier.verify(method, lake, workspace)

        tartan_runs(counter).should eq(1)
      end
    end
  end

  it "starts Lean again when the cache is off" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        counter = File.tempname("tartan-runs")
        lake = tartan_fake_lake(counter)
        method = tartan_cache_method

        Tartan::Diagnostics::Verifier.verify(method, lake, workspace)
        tartan_with_cache_disabled { Tartan::Diagnostics::Verifier.verify(method, lake, workspace) }

        tartan_runs(counter).should eq(2)
      end
    end
  end

  # A run that could not reach Lean says nothing about the method, and the key
  # cannot see whether the Lean libraries are built.  Keeping it would serve the
  # failure until someone deletes the cache directory.
  it "does not keep a verdict that came from a broken toolchain" do
    tartan_with_cache_dir do |dir|
      tartan_built_workspace do |workspace|
        key = Tartan::Cache.key(tartan_cache_method, ".", "lake")
        broken = tartan_cache_report("tartan.toolchain_error")

        Tartan::Cache.storable?(broken, workspace).should be_false
        Tartan::Cache.store(key, broken, workspace)
        Tartan::Cache.fetch(key).should be_nil
        Dir.glob(File.join(dir, "**", "*.json")).should be_empty
      end
    end
  end

  # The message from a workspace whose Lean libraries were never built can land
  # under any code, so the fact of the build decides, not the text.
  it "does not keep a verdict reached without the built libraries" do
    tartan_with_cache_dir do |dir|
      workspace = File.tempname("tartan-workspace")
      Dir.mkdir_p(workspace)
      begin
        key = Tartan::Cache.key(tartan_cache_method, ".", "lake")
        report = tartan_cache_report("lean.error")

        Tartan::Cache.storable?(report, workspace).should be_false
        Tartan::Cache.store(key, report, workspace)
        Tartan::Cache.fetch(key).should be_nil
        Dir.glob(File.join(dir, "**", "*.json")).should be_empty
      ensure
        FileUtils.rm_rf(workspace)
      end
    end
  end

  it "keeps a verdict Lean reached" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        key = Tartan::Cache.key(tartan_cache_method, ".", "lake")
        rejected = Tartan::Diagnostics::Report.new(
          [Tartan::Diagnostics::Diagnostic.new("lean.unsolved_goals", "error", "unsolved goals")] of Tartan::Diagnostics::Diagnostic,
        )

        Tartan::Cache.storable?(rejected, workspace).should be_true
        Tartan::Cache.store(key, rejected, workspace)
        Tartan::Cache.fetch(key).should_not be_nil
      end
    end
  end

  it "asks Lean again after a toolchain failure" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        counter = File.tempname("tartan-runs")
        lake = tartan_broken_lake(counter)
        method = tartan_cache_method

        first = Tartan::Diagnostics::Verifier.verify(method, lake, workspace)
        Tartan::Diagnostics::Verifier.verify(method, lake, workspace)

        first.diagnostics.map(&.code).should contain("tartan.toolchain_error")
        tartan_runs(counter).should eq(2)
      end
    end
  end

  it "proves a file without Lean when every method is cached" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        counter = File.tempname("tartan-runs")
        lake = tartan_fake_lake(counter)
        method = tartan_cache_method
        verifier = Tartan::Coverage::BatchVerifier.new(lake, workspace)

        first = verifier.verify("a.rb", [method], [] of Tartan::IR::CutoffEvent)
        second = verifier.verify("a.rb", [method], [] of Tartan::IR::CutoffEvent)

        first.map(&.verdict).should eq(["proven"])
        second.map(&.verdict).should eq(["proven"])
        tartan_runs(counter).should eq(1)
      end
    end
  end

  it "lists what the cache holds, oldest first" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        first = Tartan::Cache.key(tartan_cache_method, ".", "lake")
        second = Tartan::Cache.key(tartan_cache_method("b"), ".", "lake")
        Tartan::Cache.store(first, tartan_cache_report, workspace)
        Tartan::Cache.store(second, tartan_cache_report, workspace)
        entries = Tartan::Cache.entries

        entries.size.should eq(2)
        entries.map(&.key).should contain(first)
        entries.map(&.key).should contain(second)
        entries.sum(&.size).should be > 0
        entries.first.modified.should be <= entries.last.modified
      end
    end
  end

  it "removes nothing without a limit" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        Tartan::Cache.store(Tartan::Cache.key(tartan_cache_method, ".", "lake"), tartan_cache_report, workspace)

        Tartan::Cache.prune.should be_empty
        Tartan::Cache.entries.size.should eq(1)
      end
    end
  end

  it "removes entries older than the given age" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        old_key = Tartan::Cache.key(tartan_cache_method, ".", "lake")
        new_key = Tartan::Cache.key(tartan_cache_method("b"), ".", "lake")
        Tartan::Cache.store(old_key, tartan_cache_report, workspace)
        Tartan::Cache.store(new_key, tartan_cache_report, workspace)
        old_path = Tartan::Cache.entries.find! { |entry| entry.key == old_key }.path
        stamp = Time.utc - 10.days
        File.utime(stamp, stamp, old_path)

        removed = Tartan::Cache.prune(older_than: 5.days)

        removed.map(&.key).should eq([old_key])
        Tartan::Cache.entries.map(&.key).should eq([new_key])
      end
    end
  end

  it "removes the oldest entries to stay under a size" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        old_key = Tartan::Cache.key(tartan_cache_method, ".", "lake")
        new_key = Tartan::Cache.key(tartan_cache_method("b"), ".", "lake")
        Tartan::Cache.store(old_key, tartan_cache_report, workspace)
        Tartan::Cache.store(new_key, tartan_cache_report, workspace)
        old_path = Tartan::Cache.entries.find! { |entry| entry.key == old_key }.path
        stamp = Time.utc - 10.days
        File.utime(stamp, stamp, old_path)
        newest = Tartan::Cache.entries.last.size

        removed = Tartan::Cache.prune(max_bytes: newest)

        removed.map(&.key).should eq([old_key])
        Tartan::Cache.entries.map(&.key).should eq([new_key])
      end
    end
  end

  it "leaves a certificate bundle alone" do
    tartan_with_cache_dir do |dir|
      tartan_built_workspace do |workspace|
        Tartan::Cache.store(Tartan::Cache.key(tartan_cache_method, ".", "lake"), tartan_cache_report, workspace)
        cert_dir = File.join(dir, "certs", "cert-id")
        Dir.mkdir_p(cert_dir)
        File.write(File.join(cert_dir, "manifest.json"), "{}")

        Tartan::Cache.prune(max_bytes: 0_i64)

        Tartan::Cache.entries.should be_empty
        File.exists?(File.join(cert_dir, "manifest.json")).should be_true
      end
    end
  end

  it "reports the cache from the command line" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        Tartan::Cache.store(Tartan::Cache.key(tartan_cache_method, ".", "lake"), tartan_cache_report, workspace)
        output = IO::Memory.new
        error = IO::Memory.new
        code = Tartan::CLI.run(["cache", "stats"], output, error)

        code.should eq(0)
        output.to_s.should contain("entries    1")
        error.to_s.should be_empty
      end
    end
  end

  it "reports stats and prune as json" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        Tartan::Cache.store(Tartan::Cache.key(tartan_cache_method, ".", "lake"), tartan_cache_report, workspace)
        output = IO::Memory.new
        error = IO::Memory.new
        code = Tartan::CLI.run(["cache", "stats", "--format", "json"], output, error)

        code.should eq(0)
        error.to_s.should be_empty
        stats = JSON.parse(output.to_s)
        stats["version"].as_i.should eq(1)
        stats["entries"].as_i.should eq(1)
        stats["oldest"].as_s.should_not be_empty

        output = IO::Memory.new
        code = Tartan::CLI.run(["cache", "prune", "--max-size", "0", "--format", "json"], output, error)
        code.should eq(0)
        pruned = JSON.parse(output.to_s)
        pruned["version"].as_i.should eq(1)
        pruned["removed"].as_i.should eq(1)
        pruned["freed"].as_i.should be > 0
      end
    end
  end

  it "prunes from the command line only with a limit" do
    tartan_with_cache_dir do |_dir|
      tartan_built_workspace do |workspace|
        Tartan::Cache.store(Tartan::Cache.key(tartan_cache_method, ".", "lake"), tartan_cache_report, workspace)
        output = IO::Memory.new
        error = IO::Memory.new

        Tartan::CLI.run(["cache", "prune"], output, error).should eq(0)
        Tartan::Cache.entries.size.should eq(1)

        output = IO::Memory.new
        Tartan::CLI.run(["cache", "prune", "--max-size", "0"], output, error).should eq(0)
        output.to_s.should contain("removed    1")
        Tartan::Cache.entries.should be_empty
      end
    end
  end

  it "refuses an unknown cache command and a bad limit" do
    error = IO::Memory.new
    Tartan::CLI.run(["cache", "sweep"], STDOUT, error).should eq(2)
    error.to_s.should contain("unknown cache command")

    error = IO::Memory.new
    Tartan::CLI.run(["cache", "prune", "--older-than", "never"], STDOUT, error).should eq(2)
    error.to_s.should contain("--older-than requires a positive number of days")

    error = IO::Memory.new
    Tartan::CLI.run(["cache", "prune", "--max-size", "lots"], STDOUT, error).should eq(2)
    error.to_s.should contain("--max-size requires a positive size")

    error = IO::Memory.new
    Tartan::CLI.run(["cache", "stats", "--format", "yaml"], STDOUT, error).should eq(2)
    error.to_s.should contain("unknown format yaml")
  end
end
