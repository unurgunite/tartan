require "../spec_helper"
require "file_utils"

private def check_workflows_run(args : Array(String))
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", ["scripts/check_workflows.rb"] + args, output: output, error: error)
  {status.exit_code, output.to_s, error.to_s}
end

private def install_c_tools_fixture(dir : String, format_version : String)
  write_c_tools_scripts(dir)
  write_c_tools_tools(dir, format_version)
end

private def write_c_tools_scripts(dir : String)
  scripts = File.join(dir, "scripts")
  Dir.mkdir_p(scripts)
  path = File.join(scripts, "install_c_tools.sh")
  File.write(path, File.read(File.join(Dir.current, "scripts", "install_c_tools.sh")))
  File.chmod(path, 0o755)
  File.write(File.join(dir, ".c-tooling-versions"), "clang_format=18.1.8\nclang_tidy=18.1.8\ncppcheck=2.23.0\n")
  env_dir = File.join(dir, ".cache", "c-tools")
  Dir.mkdir_p(env_dir)
  File.write(File.join(env_dir, "env.sh"), "off\n")
end

private def write_c_tools_tools(dir : String, format_version : String)
  bin = File.join(dir, ".cache", "c-tools", "bin")
  cppcheck = File.join(dir, ".cache", "c-tools", "cppcheck", "bin")
  Dir.mkdir_p(bin)
  Dir.mkdir_p(cppcheck)
  {
    "clang-format" => "clang-format version #{format_version}",
    "clang-tidy"   => "clang-tidy version 18.1.8",
  }.each do |name, line|
    path = File.join(bin, name)
    File.write(path, "#!/bin/sh\necho '#{line}'\n")
    File.chmod(path, 0o755)
  end
  cppcheck_path = File.join(cppcheck, "cppcheck")
  File.write(cppcheck_path, "#!/bin/sh\necho 'Cppcheck 2.23.0'\n")
  File.chmod(cppcheck_path, 0o755)
  Dir.mkdir_p(File.join(cppcheck, "cfg"))
end

describe "workflow supply chain" do
  it "self-tests the pinning and toolchain checks" do
    code, output, error = check_workflows_run(["--self-test"])
    code.should eq(0)
    output.should contain("clean and refusal cases passed")
    error.should eq("")
  end

  it "accepts the repository workflows" do
    code, output, error = check_workflows_run([] of String)
    code.should eq(0)
    output.should contain("pinned and parsed")
    error.should eq("")
  end

  it "rejects an unknown option" do
    code, _, error = check_workflows_run(["--nope"])
    code.should eq(2)
    error.should contain("unknown option --nope")
  end
end

describe "pinned C tool cache" do
  it "accepts restored tools that match the pinned versions" do
    dir = File.tempname("tartan-c-tools-ok")
    Dir.mkdir_p(dir)
    begin
      install_c_tools_fixture(dir, "18.1.8")
      output = IO::Memory.new
      error = IO::Memory.new
      status = Process.run(File.join(dir, "scripts", "install_c_tools.sh"), ["--check"], output: output, error: error)
      status.exit_code.should eq(0)
      output.to_s.should contain("cached tools match")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "names the mismatch when a restored tool has another version" do
    dir = File.tempname("tartan-c-tools-mismatch")
    Dir.mkdir_p(dir)
    begin
      install_c_tools_fixture(dir, "17.0.0")
      output = IO::Memory.new
      error = IO::Memory.new
      status = Process.run(File.join(dir, "scripts", "install_c_tools.sh"), ["--check"], output: output, error: error)
      status.exit_code.should eq(2)
      error.to_s.should contain("do not match .c-tooling-versions")
      error.to_s.should contain("clang-format=17.0.0 (expected 18.1.8)")
    ensure
      FileUtils.rm_rf(dir)
    end
  end
end
