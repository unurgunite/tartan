require "../spec_helper"
require "file_utils"

private YJIT_FIXTURES_SCRIPT  = File.expand_path("../../scripts/yjit_fixtures.rb", __DIR__)
private YJIT_OVERFLOW_FIXTURE = File.expand_path("../../corpus/jit/fixnum_overflow_guard.rb", __DIR__)

private def yjit_fixtures_run(arguments : Array(String)) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [YJIT_FIXTURES_SCRIPT, *arguments], output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

private def yjit_available? : Bool
  output = IO::Memory.new
  status = Process.run("ruby", ["--disable-gems", "--yjit", "-e",
                                "exit(defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled? ? 0 : 1)"],
    output: output, error: output)
  status.success?
rescue
  false
end

describe "scripts/yjit_fixtures.rb" do
  it "self-tests the exit-locations decoder" do
    code, text = yjit_fixtures_run(["--self-test"])
    code.should eq(0)
    text.should contain("yjit fixtures self-test: exit dump decoded into side_exit lines")
  end

  it "decodes a real YJIT exit-locations dump into side_exit lines" do
    pending!("ruby is not on PATH") unless Process.find_executable("ruby")
    pending!("YJIT is not available") unless yjit_available?

    dir = File.tempname("tartan-yjit-exit")
    Dir.mkdir_p(dir)
    begin
      output = IO::Memory.new
      error = IO::Memory.new
      status = Process.run("ruby", ["--disable-gems", "--yjit", "--yjit-call-threshold=2",
                                    "--yjit-trace-exits", "--yjit-stats=quiet", YJIT_OVERFLOW_FIXTURE],
        chdir: dir, output: output, error: error)
      status.success?.should be_true
      dump = File.join(dir, "yjit_exit_locations.dump")
      File.exists?(dump).should be_true
      code, text = yjit_fixtures_run(["--decode-exit-dump", dump])
      code.should eq(0)
      text.should contain("side_exit Object#add_step@corpus/jit/fixnum_overflow_guard.rb:3 count: 2")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "reports an unreadable exit dump" do
    code, text = yjit_fixtures_run(["--decode-exit-dump", "/nonexistent/yjit_exit_locations.dump"])
    code.should eq(2)
    text.should contain("cannot decode")
  end
end
