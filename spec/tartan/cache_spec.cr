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

describe Tartan::Cache do
  it "round-trips a report" do
    tartan_with_cache_dir do |_dir|
      method = tartan_cache_method
      key = Tartan::Cache.key(method, ".", "lake")
      report = Tartan::Diagnostics::Report.new(
        [Tartan::Diagnostics::Diagnostic.new("lean.error", "error", "nope", "a.rb", 1, 2)] of Tartan::Diagnostics::Diagnostic,
        [Tartan::IR::Hypothesis.new("ruby", "helper", "helper -> Tartan.Ty.intTy", "Tartan.CallTyping \"helper\" (Tartan.Ty.intTy)")],
      )
      Tartan::Cache.store(key, report)

      cached = Tartan::Cache.fetch(key).as(Tartan::Diagnostics::Report)
      cached.verdict.should eq(report.verdict)
      cached.diagnostics.map(&.code).should eq(["lean.error"])
      cached.diagnostics.first.file.should eq("a.rb")
      cached.hypotheses.map(&.lean_prop).should eq(["Tartan.CallTyping \"helper\" (Tartan.Ty.intTy)"])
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
      counter = File.tempname("tartan-runs")
      lake = tartan_fake_lake(counter)
      method = tartan_cache_method

      Tartan::Diagnostics::Verifier.verify(method, lake)
      Tartan::Diagnostics::Verifier.verify(method, lake)

      tartan_runs(counter).should eq(1)
    end
  end

  it "starts Lean again when the cache is off" do
    tartan_with_cache_dir do |_dir|
      counter = File.tempname("tartan-runs")
      lake = tartan_fake_lake(counter)
      method = tartan_cache_method

      Tartan::Diagnostics::Verifier.verify(method, lake)
      tartan_with_cache_disabled { Tartan::Diagnostics::Verifier.verify(method, lake) }

      tartan_runs(counter).should eq(2)
    end
  end

  # A run that could not reach Lean says nothing about the method, and the key
  # cannot see whether the Lean libraries are built.  Keeping it would serve the
  # failure until someone deletes the cache directory.
  it "does not keep a verdict that came from a broken toolchain" do
    tartan_with_cache_dir do |dir|
      key = Tartan::Cache.key(tartan_cache_method, ".", "lake")
      broken = Tartan::Diagnostics::Report.new(
        [Tartan::Diagnostics::Diagnostic.new("tartan.toolchain_error", "error", "unknown module prefix 'Tartan'")] of Tartan::Diagnostics::Diagnostic,
      )

      Tartan::Cache.storable?(broken).should be_false
      Tartan::Cache.store(key, broken)
      Tartan::Cache.fetch(key).should be_nil
      Dir.glob(File.join(dir, "**", "*.json")).should be_empty
    end
  end

  it "keeps a verdict Lean reached" do
    tartan_with_cache_dir do |_dir|
      key = Tartan::Cache.key(tartan_cache_method, ".", "lake")
      rejected = Tartan::Diagnostics::Report.new(
        [Tartan::Diagnostics::Diagnostic.new("lean.unsolved_goals", "error", "unsolved goals")] of Tartan::Diagnostics::Diagnostic,
      )

      Tartan::Cache.storable?(rejected).should be_true
      Tartan::Cache.store(key, rejected)
      Tartan::Cache.fetch(key).should_not be_nil
    end
  end

  it "asks Lean again after a toolchain failure" do
    tartan_with_cache_dir do |_dir|
      counter = File.tempname("tartan-runs")
      lake = tartan_broken_lake(counter)
      method = tartan_cache_method

      first = Tartan::Diagnostics::Verifier.verify(method, lake)
      Tartan::Diagnostics::Verifier.verify(method, lake)

      first.diagnostics.map(&.code).should contain("tartan.toolchain_error")
      tartan_runs(counter).should eq(2)
    end
  end

  it "proves a file without Lean when every method is cached" do
    tartan_with_cache_dir do |_dir|
      counter = File.tempname("tartan-runs")
      lake = tartan_fake_lake(counter)
      method = tartan_cache_method
      verifier = Tartan::Coverage::BatchVerifier.new(lake)

      first = verifier.verify("a.rb", [method], [] of Tartan::IR::CutoffEvent)
      second = verifier.verify("a.rb", [method], [] of Tartan::IR::CutoffEvent)

      first.map(&.verdict).should eq(["proven"])
      second.map(&.verdict).should eq(["proven"])
      tartan_runs(counter).should eq(1)
    end
  end
end
