require "../spec_helper"

private CHECK_CVE_AUDIT_SCRIPT = File.expand_path("../../scripts/check_cve_audit.rb", __DIR__)

private def check_cve_audit_run(arguments : Array(String)) : {Int32, String}
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("ruby", [CHECK_CVE_AUDIT_SCRIPT, *arguments], output: output, error: error)
  {status.exit_code, output.to_s + error.to_s}
end

describe "scripts/check_cve_audit.rb" do
  it "passes its self-test" do
    code, text = check_cve_audit_run(["--self-test"])
    code.should eq(0)
    text.should contain("cve_audit self-test: CVE site matching")
  end

  it "rejects an unknown option" do
    code, text = check_cve_audit_run(["--nope"])
    code.should eq(2)
    text.should contain("unknown option --nope")
  end

  it "pins the vulnerable releases and records no detection" do
    baseline = JSON.parse(File.read(File.expand_path("../../scripts/cve_audit.json", __DIR__)))
    targets = baseline["targets"].as_h
    targets.size.should eq(11)
    baseline["schema_version"].should eq(1)
    cve_total = targets.sum { |_, entry| entry["cve_total"].as_i }
    cve_total.should eq(21)
    targets.each_value do |entry|
      entry["detected"].as_i.should eq(0)
    end
  end
end
