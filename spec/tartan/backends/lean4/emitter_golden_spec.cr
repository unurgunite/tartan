require "../../../spec_helper"
require "../../../support/emitter_golden_fixtures"
require "../../../support/crystal_golden_fixtures"

GOLDEN_DIR      = File.expand_path("../../../../lean/Tartan/Tests/Generated", __DIR__)
AGGREGATOR_PATH = File.expand_path("../../../../lean/Tartan/Tests/Generated.lean", __DIR__)

private def all_golden_fixtures
  Tartan::SpecSupport::EmitterGoldenFixtures.all + Tartan::SpecSupport::CrystalGoldenFixtures.all
end

private def first_golden_difference(expected : String, actual : String) : String
  expected_lines = expected.lines
  actual_lines = actual.lines
  limit = Math.max(expected_lines.size, actual_lines.size)
  limit.times do |index|
    expected_line = expected_lines[index]?
    actual_line = actual_lines[index]?
    next if expected_line == actual_line

    return "line #{index + 1}:\n  expected: #{expected_line.inspect}\n  actual:   #{actual_line.inspect}"
  end
  "no line difference"
end

describe Tartan::Backends::Lean4::Emitter do
  it "matches the committed golden Lean modules byte for byte" do
    all_golden_fixtures.each do |stem, method|
      path = File.join(GOLDEN_DIR, "#{stem}.lean")
      expected = File.read(path)
      emitter = Tartan::Backends::Lean4::Emitter.new("Tartan.Tests.Generated.#{stem}")
      actual = emitter.emit(method)

      unless actual == expected
        fail "golden mismatch for #{stem}.lean at #{first_golden_difference(expected, actual)}"
      end
    end
  end

  it "imports every golden module from the aggregator" do
    aggregator = File.read(AGGREGATOR_PATH)

    all_golden_fixtures.each do |stem, _method|
      aggregator.should contain("import Tartan.Tests.Generated.#{stem}")
    end
  end

  it "emits no sorry, admit, or custom axiom in golden modules" do
    all_golden_fixtures.each do |stem, _method|
      lean = File.read(File.join(GOLDEN_DIR, "#{stem}.lean"))
      lean.should_not match(/sorry|admit|^\s*axiom\b/)
    end
  end
end
