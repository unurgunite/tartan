require "../spec_helper"
require "file_utils"

describe "bundled contract sources" do
  it "matches the committed manifests and provenance" do
    ruby = Process.find_executable("ruby")
    pending!("ruby is not on PATH") unless ruby
    status = Process.run(ruby, ["scripts/generate_contracts.rb", "--check"], output: Process::Redirect::Close, error: Process::Redirect::Close)
    status.success?.should be_true
  end

  it "reports drift when a source line changes" do
    ruby = Process.find_executable("ruby")
    pending!("ruby is not on PATH") unless ruby
    dir = File.tempname("tartan-contracts-source")
    begin
      FileUtils.mkdir_p(File.join(dir, "scripts"))
      FileUtils.cp_r("contracts", File.join(dir, "contracts"))
      FileUtils.cp("scripts/generate_contracts.rb", File.join(dir, "scripts", "generate_contracts.rb"))
      source = File.join(dir, "contracts", "ruby", "core.rbs")
      File.write(source, File.read(source).sub("-> Int", "-> String"))
      error = IO::Memory.new
      status = Process.run(ruby, [File.join(dir, "scripts", "generate_contracts.rb"), "--check"], output: Process::Redirect::Close, error: error)
      status.success?.should be_false
      error.to_s.should contain("contracts source drift")
    ensure
      FileUtils.rm_rf(dir)
    end
  end
end
