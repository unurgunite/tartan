require "../spec_helper"
require "../support/law_pool_fixture"

private def law_fixture(name : String) : String
  File.expand_path("../fixtures/laws/#{name}", __DIR__)
end

private def law_source(name : String) : String
  File.read(law_fixture("#{name}.law"))
end

private def parse_law(name : String) : Tartan::Laws::Law
  Tartan::Laws::Parser.parse(law_source(name), "#{name}.law").first
end

private def with_law_lake(script : String, &)
  dir = File.join(Dir.tempdir, "tartan-law-lake-#{Process.pid}-#{Random.rand(1_000_000)}")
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

# The fake lake accepts the universal theorem and, for `--witness`, accepts the
# negated instance too; `fail` rejects both.
private def law_lake(mode : String) : String
  case mode
  when "prove"
    "#!/bin/sh\nfor argument in \"$@\"; do file=\"$argument\"; done\nexit 0\n"
  when "witness"
    "#!/bin/sh\nfor argument in \"$@\"; do file=\"$argument\"; done\ncase \"$(cat \"$file\")\" in *_witness*) exit 0 ;; esac\nexit 1\n"
  else
    "#!/bin/sh\nexit 1\n"
  end
end

describe Tartan::Laws::Parser do
  it "parses a law with parameters, ensures and proof" do
    law = parse_law("idempotence")

    law.name.should eq("normalize_idempotent")
    law.params.should eq(["t"])
    law.requires.should be_empty
    law.ensures.size.should eq(2)
    law.proof.should eq("exact Tartan.normalize_idempotent t")
    law.line.should eq(2)
  end

  it "parses requires and multiple parameters" do
    law = parse_law("refactor")

    law.params.should eq(["a", "b"])
    law.requires.size.should eq(1)
    law.requires.first[0].to_lean.should eq("a")
  end

  it "rejects a law without an ensures clause" do
    expect_raises(Tartan::Laws::LawError, /no ensures clause/) do
      Tartan::Laws::Parser.parse("law broken (t : Ty)\n  requires t = t\n")
    end
  end

  it "rejects an unknown variable" do
    expect_raises(Tartan::Laws::LawError) do
      Tartan::Laws::Parser.parse("law bad (t : Ty)\n  ensures normalize(x) = t\n")
    end
  end
end

describe Tartan::Laws::Evaluate do
  it "evaluates the ensures clause over concrete types" do
    law = parse_law("refuted")
    env = {"t" => Tartan::IR::Type::NilTy.new}

    Tartan::Laws::Evaluate.violates?(law, env).should be_true
  end

  it "finds a small witness and shrinks it to the first pool entry" do
    law = parse_law("refuted")
    witness = Tartan::Laws::Evaluate.witness_for(law)

    if found = witness
      found["t"].should eq(Tartan::IR::Type::Bot.new)
    else
      fail "expected a witness"
    end
  end

  it "finds no witness for a law that holds on the whole pool" do
    law = parse_law("cutoff")

    Tartan::Laws::Evaluate.witness_for(law).should be_nil
  end

  it "includes types that exercise canonical member ordering" do
    keys = Tartan::Laws::Evaluate.pool.map(&.normalize.lean_key)

    union = Tartan::IR::Type::Union.new([
      Tartan::IR::Type::NilTy.new,
      Tartan::IR::Type::IntTy.new,
    ]).normalize
    inter = Tartan::IR::Type::Intersection.new([
      Tartan::IR::Type::NilTy.new,
      Tartan::IR::Type::StringTy.new,
    ]).normalize

    keys.should contain(union.lean_key)
    keys.should contain(inter.lean_key)
  end

  it "checks requires before declaring a violation" do
    law = parse_law("roundtrip")
    mismatched = {"t" => Tartan::IR::Type::Union.new([Tartan::IR::Type::IntTy.new, Tartan::IR::Type::Bot.new])}

    Tartan::Laws::Evaluate.violates?(law, mismatched).should be_false
  end
end

describe Tartan::Backends::Lean4::LawEmitter do
  it "emits the theorem with parameters and the law proof" do
    text = Tartan::Backends::Lean4::LawEmitter.emit(parse_law("idempotence"))

    text.should contain("theorem law_normalize_idempotent (t : Tartan.Ty) :")
    text.should contain("exact Tartan.normalize_idempotent t")
    text.should contain("DecidableEq Tartan.Ty")
  end

  it "turns requires into implications" do
    text = Tartan::Backends::Lean4::LawEmitter.emit(parse_law("roundtrip"))

    text.should contain("(t = Tartan.Ty.normalize (t)) → (Tartan.Ty.normalize (t) = t)")
    text.should contain("intro h; exact h.symm")
  end

  it "defaults to decide when the law has no proof script" do
    text = Tartan::Backends::Lean4::LawEmitter.emit(parse_law("refuted"))

    text.should contain("intro t; decide")
  end

  it "emits a negated instance at the witness" do
    law = parse_law("refuted")
    text = Tartan::Backends::Lean4::LawEmitter.emit_witness(law, {"t" => Tartan::IR::Type::Bot.new})

    text.should contain("theorem law_union_bot_identity_witness")
    text.should contain("¬ (Tartan.Ty.union [Tartan.Ty.bot, Tartan.Ty.bot] = Tartan.Ty.bot) := by decide")
  end

  it "keeps the original normalize clause and proves it with native_decide" do
    law = parse_law("normalize_refuted")
    witness = {"t" => Tartan::IR::Type::Union.new([Tartan::IR::Type::IntTy.new, Tartan::IR::Type::Bot.new])}
    text = Tartan::Backends::Lean4::LawEmitter.emit_witness(law, witness)

    text.should contain("theorem law_normalize_not_identity_witness : ¬ (Tartan.Ty.normalize")
    text.should contain("= Tartan.Ty.union [Tartan.Ty.intTy, Tartan.Ty.bot]) := by native_decide")
  end

  it "includes requires in the witness certificate" do
    law = parse_law("requires_refuted")
    text = Tartan::Backends::Lean4::LawEmitter.emit_witness(law, {"t" => Tartan::IR::Type::Bot.new})

    text.should contain(
      "theorem law_requires_union_bot_witness : (Tartan.Ty.bot = Tartan.Ty.bot) ∧ " \
      "¬ (Tartan.Ty.union [Tartan.Ty.bot, Tartan.Ty.intTy] = Tartan.Ty.bot) := by decide"
    )
  end
end

describe Tartan::SpecSupport::LawPoolFixture do
  it "matches the committed Lean agreement module byte for byte" do
    path = File.expand_path("../../lean/Tartan/Tests/LawPool.lean", __DIR__)
    expected = Tartan::SpecSupport::LawPoolFixture.source
    actual = File.read(path)

    actual.should eq(expected)
  end

  it "is imported by the Lean test module" do
    aggregator = File.read(File.expand_path("../../lean/Tartan/Tests.lean", __DIR__))

    aggregator.should contain("import Tartan.Tests.LawPool")
  end
end

describe Tartan::Diagnostics::LawVerifier do
  it "reports proven when Lean accepts the theorem" do
    Dir.cd(File.expand_path("../..", __DIR__)) do
      with_law_lake(law_lake("prove")) do
        results = Tartan::Diagnostics::LawVerifier.check([law_fixture("idempotence.law")], "lake")

        results.first.verdict.should eq(Tartan::Diagnostics::Verdict::Proven)
      end
    end
  end

  it "reports refuted only when Lean accepts the witness module" do
    Dir.cd(File.expand_path("../..", __DIR__)) do
      with_law_lake(law_lake("witness")) do
        results = Tartan::Diagnostics::LawVerifier.check([law_fixture("refuted.law")], "lake")

        results.first.verdict.should eq(Tartan::Diagnostics::Verdict::Refuted)
        witness = results.first.witness || raise "expected a witness"
        witness["t"].should eq("Tartan.Ty.bot")
      end
    end
  end

  it "keeps a sampled counterexample as a cutoff when Lean rejects the witness" do
    Dir.cd(File.expand_path("../..", __DIR__)) do
      with_law_lake(law_lake("fail")) do
        results = Tartan::Diagnostics::LawVerifier.check([law_fixture("refuted.law")], "lake")

        results.first.verdict.should eq(Tartan::Diagnostics::Verdict::Cutoff)
        results.first.reason.to_s.should contain("witness module")
      end
    end
  end

  it "reports a law refuted after normalize once the witness is accepted" do
    Dir.cd(File.expand_path("../..", __DIR__)) do
      with_law_lake(law_lake("witness")) do
        results = Tartan::Diagnostics::LawVerifier.check([law_fixture("normalize_refuted.law")], "lake")

        results.first.verdict.should eq(Tartan::Diagnostics::Verdict::Refuted)
        witness = results.first.witness || raise "expected a witness"
        witness["t"].should eq("Tartan.Ty.union [Tartan.Ty.intTy, Tartan.Ty.bot]")
      end
    end
  end

  it "is a cutoff without a witness when no sampled type violates the law" do
    Dir.cd(File.expand_path("../..", __DIR__)) do
      with_law_lake(law_lake("fail")) do
        results = Tartan::Diagnostics::LawVerifier.check([law_fixture("cutoff.law")], "lake")

        results.first.verdict.should eq(Tartan::Diagnostics::Verdict::Cutoff)
        results.first.reason.to_s.should contain("no sampled type refuted")
      end
    end
  end

  it "checks normalize and requires witnesses with real Lean when lake is available" do
    pending!("lake is not on PATH") if Process.find_executable("lake").nil?
    Dir.cd(File.expand_path("../..", __DIR__)) do
      results = Tartan::Diagnostics::LawVerifier.check([
        law_fixture("normalize_refuted.law"),
        law_fixture("requires_refuted.law"),
      ], "lake")

      results.map(&.verdict).should eq([
        Tartan::Diagnostics::Verdict::Refuted,
        Tartan::Diagnostics::Verdict::Refuted,
      ])
    end
  end
end

describe "tartan law CLI" do
  it "prints a proven law and exits 0" do
    Dir.cd(File.expand_path("../..", __DIR__)) do
      with_law_lake(law_lake("prove")) do
        output = IO::Memory.new
        error = IO::Memory.new
        code = Tartan::CLI.run(["law", law_fixture("idempotence.law")], output, error)

        code.should eq(0)
        output.to_s.should contain("law normalize_idempotent: proven")
      end
    end
  end

  it "prints a refuted law with its witness and exits 1" do
    Dir.cd(File.expand_path("../..", __DIR__)) do
      with_law_lake(law_lake("witness")) do
        output = IO::Memory.new
        error = IO::Memory.new
        code = Tartan::CLI.run(["law", "--format", "json", law_fixture("refuted.law")], output, error)

        code.should eq(1)
        payload = JSON.parse(output.to_s)
        result = payload["results"].as_a.first
        result["verdict"].as_s.should eq("refuted")
        result["witness"]["t"].as_s.should eq("Tartan.Ty.bot")
      end
    end
  end

  it "exits 2 on a cutoff" do
    Dir.cd(File.expand_path("../..", __DIR__)) do
      with_law_lake(law_lake("fail")) do
        output = IO::Memory.new
        error = IO::Memory.new
        code = Tartan::CLI.run(["law", law_fixture("cutoff.law")], output, error)

        code.should eq(2)
        output.to_s.should contain("cutoff")
      end
    end
  end

  it "exits 2 with a message when a law file cannot be parsed" do
    Dir.mkdir_p(File.join(Dir.tempdir, "tartan-law-cli"))
    path = File.join(Dir.tempdir, "tartan-law-cli", "broken.law")
    File.write(path, "law broken (t : Ty)\n  requires t = t\n")
    with_law_lake(law_lake("fail")) do
      output = IO::Memory.new
      error = IO::Memory.new
      code = Tartan::CLI.run(["law", path], output, error)

      code.should eq(2)
      error.to_s.should contain("no ensures clause")
    end
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "exits 2 when lake is not on PATH" do
    original = ENV["PATH"]?
    ENV["PATH"] = ""
    output = IO::Memory.new
    error = IO::Memory.new
    code = Tartan::CLI.run(["law", law_fixture("idempotence.law")], output, error)

    code.should eq(2)
    error.to_s.should contain("lake is not on PATH")
  ensure
    if original
      ENV["PATH"] = original
    else
      ENV.delete("PATH")
    end
  end
end
