require "../../spec_helper"

private def cruby_clamp_fixture(name : String) : String
  File.expand_path("../../fixtures/cruby_c/#{name}", __DIR__)
end

private def cruby_clamp_audit(name : String) : Tartan::Frontends::CrubyC::LowFile
  dir = File.dirname(cruby_clamp_fixture(name))
  Tartan::Frontends::CrubyC::Parser.parse(cruby_clamp_fixture(name), [dir])
end

private def with_c_verify_lake(script : String, &)
  dir = File.join(Dir.tempdir, "tartan-c-verify-lake-#{Process.pid}-#{Random.rand(1_000_000)}")
  lake = File.join(dir, "lake")
  original = ENV["PATH"]?
  Dir.mkdir(dir)
  File.write(lake, script)
  File.chmod(lake, 0o755)
  ENV["PATH"] = "#{dir}:#{original}"
  yield
ensure
  if original
    ENV["PATH"] = original
  else
    ENV.delete("PATH")
  end
  if path = lake
    File.delete(path) if File.exists?(path)
  end
  if path = dir
    Dir.delete(path) if Dir.exists?(path)
  end
end

private def witness_lake : String
  "#!/bin/sh\nfor argument in \"$@\"; do file=\"$argument\"; done\ncase \"$(cat \"$file\")\" in *_witness*) exit 0 ;; esac\nexit 1\n"
end

private def run_c_verify_inferred(names : Array(String), format : String = "text") : {Int32, String, String}
  output = IO::Memory.new
  error = IO::Memory.new
  dir = File.dirname(cruby_clamp_fixture(names.first))
  paths = names.map { |name| cruby_clamp_fixture(name) }
  code = Tartan::CLI.run(["c-verify", "--include", dir, "--format", format] + paths, output, error)
  {code, output.to_s, error.to_s}
end

private def run_c_verify(names : Array(String), format : String = "text") : {Int32, String, String}
  output = IO::Memory.new
  error = IO::Memory.new
  dir = File.dirname(cruby_clamp_fixture(names.first))
  paths = names.map { |name| cruby_clamp_fixture(name) }
  code = Tartan::CLI.run(["c-verify", "--include", dir, "--platform", "lp64", "--format", format] + paths, output, error)
  {code, output.to_s, error.to_s}
end

describe Tartan::Frontends::CrubyC::ClampScan do
  it "recognises the subtractive clamp of the fixed function" do
    clamps = cruby_clamp_audit("slice_clamp.c").functions.first.clamps

    clamps.size.should eq(1)
    clamp = clamps.first
    clamp.shape.should eq(Tartan::Frontends::CrubyC::Clamp::Shape::Subtractive)
    clamp.orig.should eq("orig_len")
    clamp.pos.should eq("pos")
    clamp.len.should eq("len")
    clamp.condition.should eq("len > orig_len - pos")
  end

  it "recognises the additive clamp of the pre-fix function" do
    clamps = cruby_clamp_audit("slice_clamp_legacy.c").functions.first.clamps

    clamps.size.should eq(1)
    clamp = clamps.first
    clamp.shape.should eq(Tartan::Frontends::CrubyC::Clamp::Shape::Additive)
    clamp.condition.should eq("orig_len < pos + len")
  end

  it "keeps the source span of the condition" do
    clamp = cruby_clamp_audit("slice_clamp_legacy.c").functions.first.clamps.first

    clamp.span.file.should end_with("slice_clamp_legacy.c")
    clamp.span.start_line.should eq(13)
  end

  it "leaves out a comparison over pointer-typed locals" do
    cruby_clamp_audit("slice_clamp_pointer.c").functions.each(&.clamps.should(be_empty))
  end

  it "finds no clamp in a function without the shape" do
    cruby_clamp_audit("safe.c").functions.each(&.clamps.should(be_empty))
  end
end

describe Tartan::Backends::Lean4::CrubyEmitter do
  it "states the obligation over the clamp condition and the stored length" do
    clamp = cruby_clamp_audit("slice_clamp.c").functions.first.clamps.first
    source = Tartan::Backends::Lean4::CrubyEmitter.emit(clamp)

    source.should contain("def clamp_slice_clamp (orig_len pos len : Int64) : Int64 :=")
    source.should contain("  if len > orig_len - pos then orig_len - pos else len")
    source.should contain("theorem clamp_slice_clamp_bound (orig_len pos len : Int64) :")
    source.should contain("clamp_slice_clamp orig_len pos len ≤ orig_len - pos")
  end

  it "states a refutation at one concrete input" do
    clamp = cruby_clamp_audit("slice_clamp_legacy.c").functions.first.clamps.first
    witness = Tartan::Backends::Lean4::CrubyEmitter::Witness.new(0_i64, 1_i64, Int64::MAX)
    source = Tartan::Backends::Lean4::CrubyEmitter.emit_witness(clamp, witness)

    source.should contain("theorem clamp_slice_clamp_legacy_witness :")
    source.should contain("(0 : Int64)")
    source.should contain("Int64.maxValue")
    source.should contain("  decide")
  end

  it "states the obligation over Int32 on an ilp32 platform" do
    clamp = cruby_clamp_audit("slice_clamp.c").functions.first.clamps.first
    source = Tartan::Backends::Lean4::CrubyEmitter.emit(clamp, Tartan::Backends::Lean4::CrubyEmitter::Width::W32)

    source.should contain("def clamp_slice_clamp (orig_len pos len : Int32) : Int32 :=")
    source.should contain("theorem clamp_slice_clamp_bound (orig_len pos len : Int32) :")
    source.should contain("rw [Int32.le_iff_toInt_le]")
  end

  it "states a 32-bit refutation with Int32 literals" do
    clamp = cruby_clamp_audit("slice_clamp_legacy.c").functions.first.clamps.first
    witness = Tartan::Backends::Lean4::CrubyEmitter::Witness.new(0_i64, 1_i64, Int32::MAX.to_i64)
    source = Tartan::Backends::Lean4::CrubyEmitter.emit_witness(
      clamp, witness, Tartan::Backends::Lean4::CrubyEmitter::Width::W32)

    source.should contain("(0 : Int32)")
    source.should contain("Int32.maxValue")
  end
end

describe Tartan::CLI do
  it "prints c-verify help" do
    output = IO::Memory.new
    code = Tartan::CLI.run(["c-verify", "--help"], output, output)

    code.should eq(0)
    output.to_s.should contain("Usage: tartan c-verify")
  end

  it "requires an input path" do
    error = IO::Memory.new
    code = Tartan::CLI.run(["c-verify"], IO::Memory.new, error)

    code.should eq(2)
    error.to_s.should contain("no input paths")
  end

  it "rejects an unknown format" do
    error = IO::Memory.new
    path = cruby_clamp_fixture("slice_clamp.c")
    code = Tartan::CLI.run(["c-verify", "--format", "yaml", path], IO::Memory.new, error)

    code.should eq(2)
    error.to_s.should contain("unknown format")
  end

  it "infers the platform width from the selected Clang target" do
    clang = Process.find_executable("clang")
    fail "clang is not on PATH" unless clang
    dir = File.join(Dir.tempdir, "tartan-c-verify-clang-#{Process.pid}-#{Random.rand(1_000_000)}")
    Dir.mkdir(dir)
    wrapper = File.join(dir, "clang")
    File.write(wrapper, <<-SH)
      #!/bin/sh
      for argument in "$@"; do
        if [ "$argument" = "-dM" ]; then
          echo "#define __SIZEOF_POINTER__ 4"
          exit 0
        fi
      done
      exec "#{clang}" "$@"
      SH
    File.chmod(wrapper, 0o755)
    original = ENV["TARTAN_CLANG"]?
    ENV["TARTAN_CLANG"] = wrapper
    with_c_verify_lake("#!/bin/sh\nfor argument in \"$@\"; do file=\"$argument\"; done\ngrep -q \"(orig_len pos len : Int32)\" \"$file\"\n") do
      code, output, _error = run_c_verify_inferred(["slice_clamp.c"])

      code.should eq(0)
      output.should contain("clamp bound proven")
    end
  ensure
    if original
      ENV["TARTAN_CLANG"] = original
    else
      ENV.delete("TARTAN_CLANG")
    end
    if wrapper
      File.delete(wrapper) if File.exists?(wrapper)
    end
    if dir
      Dir.delete(dir) if Dir.exists?(dir)
    end
  end

  it "rejects an unknown platform" do
    error = IO::Memory.new
    path = cruby_clamp_fixture("slice_clamp.c")
    code = Tartan::CLI.run(["c-verify", "--platform", "vax", path], IO::Memory.new, error)

    code.should eq(2)
    error.to_s.should contain("unknown platform")
  end

  it "proves every obligation when Lean accepts every module" do
    with_c_verify_lake("#!/bin/sh\nexit 0\n") do
      code, output, error = run_c_verify(["slice_clamp.c"])

      code.should eq(0)
      error.should be_empty
      output.should contain("clamp bound proven")
    end
  end

  it "refutes the pre-fix clamp when Lean accepts only the witness module" do
    script = witness_lake
    with_c_verify_lake(script) do
      code, output, error = run_c_verify(["slice_clamp_legacy.c"])

      code.should eq(1)
      error.should be_empty
      output.should contain("refuted (orig=0, pos=1, len=9223372036854775807)")
    end
  end

  it "keeps a failed proof without a verified witness a cutoff" do
    with_c_verify_lake("#!/bin/sh\nexit 1\n") do
      code, output, _error = run_c_verify(["slice_clamp.c"])

      code.should eq(3)
      output.should contain("cutoff")
    end
  end

  it "prints a json report with the verdict" do
    script = witness_lake
    with_c_verify_lake(script) do
      code, output, _error = run_c_verify(["slice_clamp_legacy.c"], "json")

      code.should eq(1)
      result = JSON.parse(output)["results"].as_a.first
      result["function"].as_s.should eq("slice_clamp_legacy")
      result["shape"].as_s.should eq("additive")
      result["verdict"].as_s.should eq("refuted")
      result["witness"]["len"].as_i64.should eq(9_223_372_036_854_775_807_i64)
    end
  end

  it "reports no clamps for a function without the shape" do
    with_c_verify_lake("#!/bin/sh\nexit 0\n") do
      code, output, _error = run_c_verify(["safe.c"])

      code.should eq(0)
      output.should contain("No length clamps found.")
    end
  end
end
