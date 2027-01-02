require "../spec_helper"
require "file_utils"

describe "scripts/check_ci_parity.sh" do
  it "names a missing CI gate" do
    root = File.tempname("tartan-ci-parity")
    Dir.mkdir_p(File.join(root, ".github", "workflows"))
    Dir.mkdir_p(File.join(root, ".github", "actions", "crystal-check"))
    File.write(File.join(root, ".github", "workflows", "ci.yml"), File.read(".github/workflows/ci.yml").sub("crystal tool format --check", "true"))
    File.write(File.join(root, ".github", "actions", "crystal-check", "action.yml"), File.read(".github/actions/crystal-check/action.yml").sub("crystal tool format --check", "true"))
    File.write(File.join(root, "README.md"), File.read("README.md"))

    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run("bash", ["scripts/check_ci_parity.sh"], env: {"TARTAN_REPO_ROOT" => root}, output: output, error: error)
    status.exit_code.should eq(1)
    error.to_s.should contain("CI is missing the formatting gate")
  ensure
    FileUtils.rm_rf(root) if root
  end
end

describe "scripts/check_generated.sh" do
  it "names a golden module drift" do
    root = File.tempname("tartan-generated")
    Dir.mkdir_p(File.join(root, "lean", "Tartan", "Tests", "Generated"))
    File.write(File.join(root, "lean", "Tartan", "Tests", "Generated", "Sample.lean"), "committed\n")
    File.write(File.join(root, "lean", "Tartan", "Tests", "Generated.lean"), "committed\n")
    generator = File.join(root, "fake-generator.sh")
    File.write(generator, "#!/usr/bin/env bash\nset -euo pipefail\nmkdir -p \"$TARTAN_GOLDEN_OUT/Generated\"\necho \"drift\" > \"$TARTAN_GOLDEN_OUT/Generated/Sample.lean\"\necho \"drift\" > \"$TARTAN_GOLDEN_OUT/Generated.lean\"\necho \"drift\" > \"$TARTAN_GOLDEN_OUT/LawPool.lean\"\n")
    File.chmod(generator, 0o755)

    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(
      "bash", ["scripts/check_generated.sh"],
      env: {"TARTAN_REPO_ROOT" => root, "TARTAN_GENERATE_CMD" => "/bin/bash #{generator}"},
      output: output, error: error,
    )
    status.exit_code.should eq(1)
    error.to_s.should contain("golden Lean modules differ from the generator output")
  ensure
    FileUtils.rm_rf(root) if root
  end
end
