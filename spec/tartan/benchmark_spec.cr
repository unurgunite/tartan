require "../spec_helper"

describe "scripts/benchmark.sh" do
  it "reports a missing Lean toolchain with exit 2" do
    output = IO::Memory.new
    error = IO::Memory.new
    status = Process.run(
      "bash", ["scripts/benchmark.sh"],
      env: {"PATH" => "/usr/bin:/bin"}, output: output, error: error,
    )
    status.exit_code.should eq(2)
    error.to_s.should contain("Lean is not available")
  end

  it "budgets exactly the metrics the script measures" do
    measured = File.read("scripts/benchmark.sh").lines.compact_map(&.match(/printf '([a-z_]+)\\t/)).map(&.[1])
    budgets = File.read("scripts/benchmarks.txt").lines.compact_map do |line|
      next if line.empty? || line.starts_with?('#')
      fields = line.split('\t')
      fields.first if fields.size == 2
    end
    measured.should eq(budgets)
  end

  it "reads the budget file as name and tab separated milliseconds" do
    lines = File.read("scripts/benchmarks.txt").lines
    metrics = lines.select { |line| line.starts_with?("lean_cold_ms") || line.starts_with?("coverage_corpus_cold_ms") }
    metrics.size.should eq(2)
    metrics.each(&.split('\t').size.should(eq(2)))
  end
end
