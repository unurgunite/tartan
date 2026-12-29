require "../spec_helper"

private EXTRACT_ZJIT_SCRIPT = File.expand_path("../../scripts/extract_zjit_hir.rb", __DIR__)

private def extract_zjit_run(arguments : Array(String), input : String = "") : {Int32, String, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [EXTRACT_ZJIT_SCRIPT, *arguments], input: IO::Memory.new(input), output: output, error: error)
  {status.exit_code, output.to_s, error.to_s}
end

describe "scripts/extract_zjit_hir.rb" do
  it "self-tests extraction and foreign-line counting" do
    code, output, error = extract_zjit_run(["--self-test"])
    code.should eq(0)
    error.should be_empty
    output.should contain("zjit_extract self-test: interleaved HIR separated, framing checked and foreign lines counted")
  end

  it "extracts HIR from stdin and counts foreign lines" do
    raw = "noise\nOptimized HIR:\nfn f@x.rb:1\nbb0:\n  Return v0\nmore noise\n"
    code, output, error = extract_zjit_run(["-"], raw)
    code.should eq(0)
    output.should eq("Optimized HIR:\nfn f@x.rb:1\nbb0:\n  Return v0\n")
    error.should contain("1 functions, 2 foreign lines")
  end

  it "drops indented test output and rejects malformed framing" do
    raw = "Optimized HIR:\nfn f@x.rb:1\nbb0():\n  Return v0\n     12:     assert_equal(1, 2)\n"
    code, output, error = extract_zjit_run(["-"], raw)
    code.should eq(0)
    output.should eq("Optimized HIR:\nfn f@x.rb:1\nbb0():\n  Return v0\n")
    error.should contain("1 functions, 1 foreign lines")

    code, _, error = extract_zjit_run(["-"], "Optimized HIR:\nfn f@x.rb:1\n  Return v0\n")
    code.should eq(2)
    error.should contain("instruction outside a block")
  end

  it "rejects a capture without HIR functions" do
    code, _, error = extract_zjit_run(["-"], "only noise\n")
    code.should eq(2)
    error.should contain("no HIR functions")
  end

  it "rejects unknown options and missing input" do
    code, _, error = extract_zjit_run(["--bogus"])
    code.should eq(2)
    error.should contain("unknown option --bogus")

    code, _, error = extract_zjit_run(["/nonexistent/zjit.raw"])
    code.should eq(2)
    error.should contain("zjit_extract")
  end
end
