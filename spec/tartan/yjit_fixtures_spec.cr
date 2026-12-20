require "../spec_helper"

describe "YJIT fixture model wiring" do
  it "maps every corpus fixture to a Lean theorem" do
    ruby = Process.find_executable("ruby")
    pending!("ruby is not on PATH") unless ruby
    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(ruby, ["scripts/yjit_fixtures.rb", "--models-only"], output: output, error: error)
    status.success?.should be_true
    output.to_s.should contain("model cases linked")
  end
end
