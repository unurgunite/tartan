require "../spec_helper"
require "file_utils"

private def with_gem_rbs_dir(&)
  dir = File.join(Dir.tempdir, "tartan-gem-rbs-#{Process.pid}-#{Random.rand(1_000_000)}")
  FileUtils.mkdir_p(File.join(dir, "sig"))
  File.write(File.join(dir, "sig", "calc.rbs"), <<-RBS)
    class Calc
      def echo: (Integer x) -> Integer
    end
    RBS
  File.write(File.join(dir, "calc.rb"), <<-RUBY)
    class Calc
      def echo(x)
        x
      end
    end
    RUBY
  yield dir
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

private def gem_declarations(dir : String) : Tuple(String, String)
  path = File.join(dir, "declarations.json")
  output = IO::Memory.new
  error = IO::Memory.new
  code = Tartan::CLI.run(
    ["declarations", "--gem", "calc", "--gem-version", "1.0.0", "-o", path, File.join(dir, "sig")],
    output, error,
  )
  code.should eq(0)
  {path, File.read(path)}
end

private def with_fake_lake(&)
  dir = File.join(Dir.tempdir, "tartan-gem-lake-#{Process.pid}-#{Random.rand(1_000_000)}")
  lake = File.join(dir, "lake")
  original = ENV["PATH"]?
  Dir.mkdir(dir)
  File.write(lake, "#!/bin/sh\nexit 0\n")
  File.chmod(lake, 0o755)
  ENV["PATH"] = "#{dir}:#{original}"
  yield
ensure
  if original
    ENV["PATH"] = original
  else
    ENV.delete("PATH")
  end
  File.delete(lake) if lake && File.exists?(lake)
  Dir.delete(dir) if dir && Dir.exists?(dir)
end

private def run_verify_with_gem(
  source : String,
  declarations : String,
  flags : Array(String) = [] of String,
) : Tuple(Int32, String, String)
  output = IO::Memory.new
  error = IO::Memory.new
  code = Tartan::CLI.run(
    ["verify", source, "--declarations", declarations, "--format", "text"] + flags,
    output, error,
  )
  {code, output.to_s, error.to_s}
end

describe Tartan::Contracts::GemRbs do
  it "records gem provenance and derives trust from flags or an allowlist" do
    with_gem_rbs_dir do |dir|
      path, text = gem_declarations(dir)
      set = Tartan::Contracts::Declarations.load(path)
      external = set.external || raise("expected external provenance")

      external.gem.should eq("calc")
      external.version.should eq("1.0.0")
      external.files.first.path.should end_with("sig/calc.rbs")
      external.files.first.sha256.size.should eq(64)
      external.digest.size.should eq(64)
      set.trust_status.should eq("assumed")

      Tartan::Contracts::GemRbs.apply(set, true).trust_status.should eq("verified")
      assumed = Tartan::Contracts::Declarations.from_json(text)
      Tartan::Contracts::GemRbs.apply(assumed).trust_status.should eq("assumed")

      allowlist = File.join(dir, "allowlist.json")
      File.write(allowlist, %({"schema_version":1,"entries":[{"gem":"calc","version":"1.0.0","digest":"#{external.digest}"}]}))
      Tartan::Contracts::GemRbs.allowlisted?(assumed, allowlist).should be_true
      File.write(allowlist, %({"schema_version":1,"entries":[{"gem":"calc","version":"0.9.0","digest":"#{external.digest}"}]}))
      Tartan::Contracts::GemRbs.allowlisted?(assumed, allowlist).should be_false
    end
  end

  it "requires gem name and version together" do
    with_gem_rbs_dir do |dir|
      error = IO::Memory.new
      code = Tartan::CLI.run(["declarations", "--gem", "calc", File.join(dir, "sig")], IO::Memory.new, error)

      code.should eq(2)
      error.to_s.should contain("--gem and --gem-version must be supplied together")
    end
  end

  it "marks external signatures as assumptions and shows their provenance" do
    with_gem_rbs_dir do |dir|
      path, _text = gem_declarations(dir)
      declarations = Tartan::Contracts::Declarations.load(path)
      result = Tartan::Frontends.translate_file(File.join(dir, "calc.rb"), declarations)
      method = result.methods.first
      assumption = method.assumptions.find!(&.external?)

      assumption.reference.should eq("Calc#echo")
      assumption.gem.should eq("calc")
      assumption.version.should eq("1.0.0")
      assumption.file.to_s.should end_with("sig/calc.rbs")
      assumption.digest.should eq(declarations.external.try(&.digest))
      assumption.status.should eq("assumed")

      report = Tartan::Diagnostics::Report.new(assumptions: Tartan::Diagnostics::Verifier.assumptions_for(method))
      report.verdict_text.should eq("proven assuming external signature")
      report.to_text.should contain("Verdict: proven assuming external signature.")
      report.to_text.should contain("assuming: external_signature Calc#echo")
      report.to_text.should contain("gem=calc, version=1.0.0")
      report.to_json.should contain(%("verdict_text":"proven assuming external signature"))
      report.to_json.should contain(%("source":"external_signature"))
      report.to_json.should contain(%("status":"assumed"))
    end
  end

  it "lists external assumptions under --strict and verifies them under --trust-gem-rbs" do
    with_gem_rbs_dir do |dir|
      path, text = gem_declarations(dir)
      source = File.join(dir, "calc.rb")
      with_fake_lake do
        code, output, _error = run_verify_with_gem(source, path)
        code.should eq(0)
        output.should contain("Verdict: proven assuming external signature.")
        output.should contain("status=assumed")

        code, output, _error = run_verify_with_gem(source, path, ["--strict"])
        code.should eq(3)
        output.should contain("assuming: external_signature Calc#echo")

        code, output, _error = run_verify_with_gem(source, path, ["--trust-gem-rbs"])
        code.should eq(0)
        output.should contain("status=verified")

        digest = Tartan::Contracts::Declarations.from_json(text).external.try(&.digest) || raise("missing digest")
        allowlist = File.join(dir, "allowlist.json")
        File.write(allowlist, %({"schema_version":1,"entries":[{"gem":"calc","version":"1.0.0","digest":"#{digest}"}]}))
        original = ENV["TARTAN_GEM_RBS_ALLOWLIST"]?
        begin
          ENV["TARTAN_GEM_RBS_ALLOWLIST"] = allowlist
          code, output, _error = run_verify_with_gem(source, path)
          code.should eq(0)
          output.should contain("status=verified")
        ensure
          if original
            ENV["TARTAN_GEM_RBS_ALLOWLIST"] = original
          else
            ENV.delete("TARTAN_GEM_RBS_ALLOWLIST")
          end
        end
      end
    end
  end

  it "falls back with a warning when a rejected gem signature is loaded" do
    with_gem_rbs_dir do |dir|
      path, text = gem_declarations(dir)
      File.write(path, text.sub("{", %({"rejected":["Calc#echo"],)))
      set = Tartan::Contracts::Declarations.load(path)

      set.lookup("Calc", "echo", false).should be_nil
      result = Tartan::Frontends.translate_file(File.join(dir, "calc.rb"), set)
      result.warnings.should contain("external signature Calc#echo was rejected: falling back to inferred types")
      result.methods.first.assumptions.any?(&.external?).should be_false

      with_fake_lake do
        code, _output, error = run_verify_with_gem(File.join(dir, "calc.rb"), path)
        code.should eq(2)
        error.should contain("external signature Calc#echo was rejected")
      end
    end
  end

  it "passes the gem RBS conformance self-test" do
    root = File.expand_path("../..", __DIR__)
    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(
      "ruby",
      ["scripts/check_gem_rbs.rb", "--self-test"],
      env: {"TARTAN_BIN" => File.join(root, "bin", "tartan")},
      output: output,
      error: error,
      chdir: root,
    )

    status.success?.should be_true
    output.to_s.should contain("gem-rbs self-test: wrong gem signature caught and rejected")
  end
end
