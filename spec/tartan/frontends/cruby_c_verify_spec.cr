require "file_utils"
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

  it "carries dominating if conditions into the clamp as preconditions" do
    function = cruby_clamp_audit("clamp_guarded.c").functions.find! { |item| item.name == "guarded_additive_refuted" }
    clamp = function.clamps.first

    clamp.preconditions.map(&.to_lean).should eq(["len ≥ (0 : Int64)", "len < (100 : Int64)"])
  end

  it "negates the condition in the else branch" do
    function = cruby_clamp_audit("clamp_guarded.c").functions.find! { |item| item.name == "else_negated" }
    clamp = function.clamps.first

    clamp.preconditions.map(&.to_lean).should eq(["len ≥ (0 : Int64)"])
  end

  it "negates a disjunction into both conjuncts after a rejecting branch" do
    function = cruby_clamp_audit("clamp_guarded.c").functions.find! { |item| item.name == "or_guard" }
    clamp = function.clamps.first

    clamp.preconditions.map(&.to_lean).should eq(["len ≥ (0 : Int64)", "orig_len ≥ len"])
  end

  it "drops preconditions that do not dominate the clamp" do
    functions = cruby_clamp_audit("clamp_path_negative.c").functions

    functions.each { |function| function.clamps.first.preconditions.should be_empty }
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
    source.should contain("bv_decide")
  end

  it "states a 32-bit refutation with Int32 literals" do
    clamp = cruby_clamp_audit("slice_clamp_legacy.c").functions.first.clamps.first
    witness = Tartan::Backends::Lean4::CrubyEmitter::Witness.new(0_i64, 1_i64, Int32::MAX.to_i64)
    source = Tartan::Backends::Lean4::CrubyEmitter.emit_witness(
      clamp, witness, Tartan::Backends::Lean4::CrubyEmitter::Width::W32)

    source.should contain("(0 : Int32)")
    source.should contain("Int32.maxValue")
  end

  it "emits path preconditions as hypotheses of the clamp theorem" do
    function = cruby_clamp_audit("clamp_guarded.c").functions.find! { |item| item.name == "guarded_additive_bounded" }
    clamp = function.clamps.first
    source = Tartan::Backends::Lean4::CrubyEmitter.emit(clamp)

    source.should contain("(h0 : pos ≥ (0 : Int64)) →")
    source.should contain("(h3 : len ≤ (1000000 : Int64)) →")
    source.should contain("intro h0 h1 h2 h3")
    source.should contain("bv_decide")
  end

  it "checks a witness against the path preconditions" do
    function = cruby_clamp_audit("clamp_guarded.c").functions.find! { |item| item.name == "guarded_additive_refuted" }
    clamp = function.clamps.first
    witness = Tartan::Backends::Lean4::CrubyEmitter::Witness.new(0_i64, Int64::MAX, 1_i64)
    source = Tartan::Backends::Lean4::CrubyEmitter.emit_witness(clamp, witness)

    source.should contain("((1 : Int64) ≥ (0 : Int64))")
    source.should contain("((1 : Int64) < (100 : Int64))")
    source.should contain("∧")
  end

  it "closes a guarded clamp with Lean when the core is built" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")
    pending!("Lean core is not built") unless File.exists?(File.join("lean", ".lake", "build", "lib", "lean", "Tartan.olean"))
    function = cruby_clamp_audit("clamp_guarded.c").functions.find! { |item| item.name == "guarded_additive_bounded" }
    source = Tartan::Backends::Lean4::CrubyEmitter.emit(function.clamps.first)
    path = File.join(Dir.tempdir, "tartan-cruby-guard-#{Process.pid}-#{Random.rand(1_000_000)}.lean")
    File.write(path, source)
    begin
      Tartan::Diagnostics::LeanRunner.run("lake", path, File.join(Dir.current, "lean")).success?.should be_true
    ensure
      File.delete(path) if File.exists?(path)
    end
  end

  it "checks a guarded witness with Lean when the core is built" do
    pending!("lake is not on PATH") unless Process.find_executable("lake")
    pending!("Lean core is not built") unless File.exists?(File.join("lean", ".lake", "build", "lib", "lean", "Tartan.olean"))
    function = cruby_clamp_audit("clamp_guarded.c").functions.find! { |item| item.name == "guarded_additive_refuted" }
    clamp = function.clamps.first
    witness = Tartan::Diagnostics::CrubyVerifier.witness_for(clamp)
    fail "no guarded witness" unless witness
    source = Tartan::Backends::Lean4::CrubyEmitter.emit_witness(clamp, witness)
    path = File.join(Dir.tempdir, "tartan-cruby-guard-witness-#{Process.pid}-#{Random.rand(1_000_000)}.lean")
    File.write(path, source)
    begin
      Tartan::Diagnostics::LeanRunner.run("lake", path, File.join(Dir.current, "lean")).success?.should be_true
    ensure
      File.delete(path) if File.exists?(path)
    end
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

  it "reads the Clang pointer size in bytes as bits" do
    dir = File.join(Dir.tempdir, "tartan-pointer-bits-#{Process.pid}-#{Random.rand(1_000_000)}")
    Dir.mkdir(dir)
    wrapper = File.join(dir, "clang")
    File.write(wrapper, "#!/bin/sh\necho '#define __SIZEOF_POINTER__ 8'\n")
    File.chmod(wrapper, 0o755)
    original = ENV["TARTAN_CLANG"]?
    ENV["TARTAN_CLANG"] = wrapper
    Tartan::Frontends::CrubyC::Parser.pointer_bits.should eq(64)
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
    with_c_verify_cache do
      with_c_verify_lake("#!/bin/sh\nexit 1\n") do
        code, output, _error = run_c_verify(["slice_clamp.c"])

        code.should eq(3)
        output.should contain("cutoff")
      end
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

describe Tartan::Frontends::CrubyC::ClampScan do
  it "recognises equivalent forms of the subtractive clamp" do
    names = cruby_clamp_audit("clamp_forms.c").functions.map(&.name)
    clamps = cruby_clamp_audit("clamp_forms.c").functions.map(&.clamps)
    names.size.should eq(4)
    clamps.flatten.each do |clamp|
      clamp.shape.should eq(Tartan::Frontends::CrubyC::Clamp::Shape::Subtractive)
      clamp.orig.should eq("orig_len")
      clamp.pos.should eq("pos")
      clamp.len.should eq("len")
    end
  end

  it "records a clamp-shaped statement it cannot recognise with a reason" do
    function = cruby_clamp_audit("clamp_unrecognised.c").functions.first
    function.clamps.should be_empty
    unrecognised = function.unrecognised_clamps
    unrecognised.size.should eq(1)
    unrecognised.first.reason.should contain("does not bound len")
    unrecognised.first.span.start_line.should eq(10)
  end

  it "recognises non-strict and disjunctive clamp forms" do
    functions = cruby_clamp_audit("clamp_extended_forms.c").functions

    functions.size.should eq(3)
    functions.each do |function|
      clamp = function.clamps.first
      clamp.shape.should eq(Tartan::Frontends::CrubyC::Clamp::Shape::Subtractive)
      clamp.orig.should eq("orig_len")
      clamp.pos.should eq("pos")
      clamp.len.should eq("len")
    end
  end
end

describe Tartan::Diagnostics::CrubyVerifier do
  it "draws witnesses from a boundary pool larger than the old fixed list" do
    pool = Tartan::Diagnostics::CrubyVerifier.search_pool
    pool.should contain(Int64::MAX)
    pool.should contain(Int64::MIN)
    pool.should contain(-3_i64)
    pool.should contain(Int64::MIN + 1)
    pool.size.should be > 9
    pool.size.should eq(pool.uniq.size)
  end

  it "finds a witness for the legacy clamp" do
    clamp = cruby_clamp_audit("slice_clamp_legacy.c").functions.first.clamps.first
    witness = Tartan::Diagnostics::CrubyVerifier.witness_for(clamp)
    witness.should_not be_nil
    witness.try(&.len).should eq(Int64::MAX)
  end

  it "filters witnesses by the path preconditions" do
    function = cruby_clamp_audit("clamp_guarded.c").functions.find! { |item| item.name == "guarded_additive_refuted" }
    clamp = function.clamps.first
    witness = Tartan::Diagnostics::CrubyVerifier.witness_for(clamp)

    witness.should_not be_nil
    witness.try do |found|
      found.len.should be >= 0
      found.len.should be < 100
    end
  end
end

describe Tartan::Frontends::CrubyC::BoundsScan do
  it "recognises a guarded RARRAY_AREF and ties it to the length local" do
    bounds = cruby_clamp_audit("bounds_guarded.c").functions.first.bounds

    bounds.size.should eq(1)
    access = bounds.first
    access.array.should eq("ary")
    access.index.should eq("i")
    access.length.should eq("len")
    access.guarded?.should be_true
    access.span.start_line.should eq(13)
  end

  it "marks an RARRAY_AREF with no bounds check as unguarded" do
    bounds = cruby_clamp_audit("bounds_unguarded.c").functions.first.bounds

    bounds.size.should eq(1)
    bounds.first.guarded?.should be_false
  end

  it "recognises guarded RARRAY_PTR and RSTRING_PTR accesses with their length locals" do
    bounds = cruby_clamp_audit("bounds_ptr_guarded.c").functions.flat_map(&.bounds)

    bounds.size.should eq(4)
    array = bounds.find! { |access| access.function == "bounds_ptr_guarded" }
    array.array.should eq("ary")
    array.index.should eq("i")
    array.length.should eq("len")
    array.guarded?.should be_true
    offset = bounds.find! { |access| access.function == "bounds_ptr_offset_guarded" }
    offset.array.should eq("ary")
    offset.guarded?.should be_true
    string = bounds.find! { |access| access.function == "bounds_string_guarded" }
    string.array.should eq("str")
    string.length.should eq("len")
    string.guarded?.should be_true
    string_offset = bounds.find! { |access| access.function == "bounds_string_offset_guarded" }
    string_offset.guarded?.should be_true
  end

  it "marks unguarded RARRAY_PTR and RSTRING_PTR accesses as unguarded" do
    bounds = cruby_clamp_audit("bounds_ptr_unguarded.c").functions.flat_map(&.bounds)

    bounds.size.should eq(3)
    bounds.all? { |access| !access.guarded? }.should be_true
  end
end

describe Tartan::Backends::Lean4::CrubyEmitter do
  it "states the bounds obligation and its witness" do
    access = cruby_clamp_audit("bounds_guarded.c").functions.first.bounds.first
    source = Tartan::Backends::Lean4::CrubyEmitter.emit_bounds(access)
    source.should contain("theorem bounds_bounds_guarded (len i : Int64)")
    source.should contain("(Int64.toInt i).toNat < (Int64.toInt len).toNat")
    witness = Tartan::Backends::Lean4::CrubyEmitter.emit_bounds_witness(access, 0_i64, 0_i64)
    witness.should contain("theorem bounds_bounds_guarded_witness :")
    witness.should contain("decide")
  end
end

describe Tartan::CLI do
  it "proves the equivalent clamp forms" do
    with_c_verify_lake("#!/bin/sh\nexit 0\n") do
      code, output, error = run_c_verify(["clamp_forms.c"])

      code.should eq(0)
      error.should be_empty
      output.lines.count(&.includes?("clamp bound proven")).should eq(4)
    end
  end

  it "reports an unrecognised clamp as a cutoff with a reason" do
    with_c_verify_lake("#!/bin/sh\nexit 0\n") do
      code, output, _error = run_c_verify(["clamp_unrecognised.c"])

      code.should eq(3)
      output.should contain("cutoff")
      output.should contain("does not bound len")
    end
  end

  it "proves the extended equivalent clamp forms" do
    with_c_verify_lake("#!/bin/sh\nexit 0\n") do
      code, output, error = run_c_verify(["clamp_extended_forms.c"])

      code.should eq(0)
      error.should be_empty
      output.lines.count(&.includes?("clamp bound proven")).should eq(3)
    end
  end

  it "reports a guarded clamp witness that satisfies the guard" do
    with_c_verify_lake(witness_lake) do
      code, output, _error = run_c_verify(["clamp_guarded.c"], "json")

      results = JSON.parse(output)["results"].as_a
      refuted = results.find! { |item| item["function"].as_s == "guarded_additive_refuted" }
      refuted["verdict"].as_s.should eq("refuted")
      refuted["witness"]["len"].as_i64.should be < 100
      code.should eq(1)
    end
  end
end

describe Tartan::Diagnostics::CrubyVerifier do
  it "searches a pool that strictly extends the old nine-value list" do
    old = [0_i64, 1_i64, -1_i64, 2_i64, -2_i64, 3_i64, Int64::MAX, Int64::MIN, Int64::MAX - 1]
    pool = Tartan::Diagnostics::CrubyVerifier.search_pool
    old.each { |value| pool.should contain(value) }
    (pool - old).should_not be_empty
  end

  it "keeps the 32-bit witness pool within Int32" do
    width = Tartan::Backends::Lean4::CrubyEmitter::Width::W32
    pool = Tartan::Diagnostics::CrubyVerifier.search_pool(width)
    pool.each { |value| (value >= Int32::MIN.to_i64 && value <= Int32::MAX.to_i64).should be_true }
  end
end

describe Tartan::CLI do
  it "refutes the additive clamp written with a swapped comparison" do
    script = witness_lake
    with_c_verify_lake(script) do
      code, output, _error = run_c_verify(["clamp_additive_reordered.c"])

      code.should eq(1)
      output.should contain("clamp bound refuted")
    end
  end

  it "proves a guarded element access and refutes an unguarded one" do
    script = "#!/bin/sh\nfor a in \"$@\"; do f=\"$a\"; done\ncase \"$(cat \"$f\")\" in *witness*) exit 0 ;; esac\nexit 0\n"
    with_c_verify_lake(script) do
      code, output, _error = run_c_verify(["bounds_guarded.c", "bounds_unguarded.c"], "json")
      results = JSON.parse(output)["results"].as_a
      results.find! { |item| item["function"].as_s == "bounds_guarded" }["verdict"].as_s.should eq("proven")
      unguarded = results.find! { |item| item["function"].as_s == "bounds_unguarded" }
      unguarded["verdict"].as_s.should eq("refuted")
      unguarded["witness"]["index"].as_i64.should eq(0)
      unguarded["witness"]["len"].as_i64.should eq(0)
      code.should eq(1)
    end
  end

  it "proves guarded pointer and string accesses and refutes unguarded ones" do
    script = "#!/bin/sh\nfor a in \"$@\"; do f=\"$a\"; done\ncase \"$(cat \"$f\")\" in *witness*) exit 0 ;; esac\nexit 0\n"
    with_c_verify_lake(script) do
      code, output, _error = run_c_verify(["bounds_ptr_guarded.c", "bounds_ptr_unguarded.c"], "json")
      results = JSON.parse(output)["results"].as_a
      %w[bounds_ptr_guarded bounds_ptr_offset_guarded bounds_string_guarded bounds_string_offset_guarded].each do |name|
        results.find! { |item| item["function"].as_s == name }["verdict"].as_s.should eq("proven")
      end
      %w[bounds_ptr_unguarded bounds_ptr_offset_unguarded bounds_string_unguarded].each do |name|
        item = results.find! { |item| item["function"].as_s == name }
        item["verdict"].as_s.should eq("refuted")
        item["witness"]["index"].as_i64.should eq(0)
        item["witness"]["len"].as_i64.should eq(0)
      end
      code.should eq(1)
    end
  end
end

private def with_c_verify_cache(&)
  dir = File.join(Dir.tempdir, "tartan-c-verify-cache-#{Process.pid}-#{Random.rand(1_000_000)}")
  Dir.mkdir_p(dir)
  original = ENV["TARTAN_CACHE_DIR"]?
  ENV["TARTAN_CACHE_DIR"] = dir
  yield
ensure
  if original
    ENV["TARTAN_CACHE_DIR"] = original
  else
    ENV.delete("TARTAN_CACHE_DIR")
  end
  FileUtils.rm_rf(dir) if dir
end

describe Tartan::Diagnostics::CrubyVerifier do
  it "reuses a cached verdict without running Lean again" do
    with_c_verify_cache do
      script = "#!/bin/sh\nfor a in \"$@\"; do f=\"$a\"; done\ncase \"$(cat \"$f\")\" in *_witness*) exit 0 ;; esac\nexit 1\n"
      with_c_verify_lake(script) do
        # Skip when the workspace has no built core: cutoffs are not cached.
        if File.exists?(File.join("lean", ".lake", "build", "lib", "lean", "Tartan.olean"))
          dir = File.dirname(cruby_clamp_fixture("slice_clamp_legacy.c"))
          first = Tartan::Diagnostics::CrubyVerifier.check([cruby_clamp_fixture("slice_clamp_legacy.c")], [dir], Process.find_executable("lake"))
          first.first.verdict.refuted?.should be_true
          first.first.cached?.should be_false

          second = Tartan::Diagnostics::CrubyVerifier.check([cruby_clamp_fixture("slice_clamp_legacy.c")], [dir], Process.find_executable("lake"))
          second.first.verdict.refuted?.should be_true
          second.first.cached?.should be_true
          second.first.witness.try(&.len).should eq(Int64::MAX)
        end
      end
    end
  end

  it "finds Ruby headers without --include" do
    path = cruby_clamp_fixture("slice_clamp.c")
    includes = Tartan::Frontends::CrubyC::Parser.effective_includes(path, [] of String)
    # Either a Ruby install supplied headers or the environment has none; in the
    # latter case the fixture still parses through ruby_stub.h beside it.
    includes.each { |dir| Dir.exists?(dir).should be_true }
    file = Tartan::Frontends::CrubyC::Parser.parse(path, [] of String)
    file.functions.size.should eq(1)
  end

  it "reads include paths from a compile_commands.json" do
    dir = File.join(Dir.tempdir, "tartan-cc-#{Process.pid}-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(dir)
    target = File.join(dir, "unit.c")
    File.write(target, "#include \"ruby_stub.h\"\nlong f(long x) { return x; }\n")
    File.write(File.join(dir, "compile_commands.json"), %([{"directory":"#{dir}","file":"unit.c","arguments":["clang","-I#{File.dirname(cruby_clamp_fixture("slice_clamp.c"))}"]}]))
    includes = Tartan::Frontends::CrubyC::Parser.compile_database_includes(target)
    includes.should contain(File.dirname(cruby_clamp_fixture("slice_clamp.c")))
    FileUtils.rm_rf(dir)
  end

  it "splits a compile_commands command string honouring quoted paths" do
    dir = File.join(Dir.tempdir, "tartan-cc-#{Process.pid}-#{Random.rand(1_000_000)}")
    spaced = File.join(dir, "include dir")
    Dir.mkdir_p(spaced)
    target = File.join(dir, "unit.c")
    File.write(target, "#include \"ruby_stub.h\"\nlong f(long x) { return x; }\n")
    File.write(File.join(dir, "compile_commands.json"),
      %([{"directory":"#{dir}","file":"unit.c","command":"clang -I'#{spaced}' -c unit.c"}]))
    includes = Tartan::Frontends::CrubyC::Parser.compile_database_includes(target)
    includes.should contain(spaced)
    FileUtils.rm_rf(dir)
  end
end
