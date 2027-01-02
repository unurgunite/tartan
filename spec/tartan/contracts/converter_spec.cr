require "../../spec_helper"
require "file_utils"

private def declaration_fixture(name : String) : String
  File.expand_path("../../fixtures/declarations/#{name}", __DIR__)
end

private def converter_signature(
  result : Tartan::Contracts::Converter::Result,
  symbol : String,
) : Tartan::Contracts::Declarations::Signature
  result.signatures.find! { |signature| signature.symbol == symbol }
end

private def with_converter_dir(&)
  dir = File.join(Dir.tempdir, "tartan-converter-#{Process.pid}-#{Random.rand(1_000_000)}")
  FileUtils.mkdir_p(File.join(dir, "nested"))
  yield dir
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

describe Tartan::Contracts::Converter do
  it "converts RBS signatures into an accepted declarations document" do
    result = Tartan::Contracts::Converter.convert_paths([declaration_fixture("calc.rbs")])

    result.source.should eq("rbs")
    result.source_version.should start_with("tartan ")
    result.diagnostics.size.should eq(1)
    result.diagnostics.first.message.should contain("intersection types are not supported")
    result.signatures.any?(&.method.==("unsupported")).should be_false

    answer = converter_signature(result, "Calc#answer")
    answer.return_type.should eq(Tartan::IR::Type::IntTy.new)
    label = converter_signature(result, "Calc#label")
    label.params.map(&.name).should eq(["name", "n"])
    label.params.map(&.kind).should eq([
      Tartan::Contracts::Declarations::Kind::Required,
      Tartan::Contracts::Declarations::Kind::Optional,
    ])
    label.return_type.should eq(Tartan::IR::Type::Union.new([
      Tartan::IR::Type::NilTy.new,
      Tartan::IR::Type::StringTy.new,
    ]).normalize)
    names = converter_signature(result, "Calc#names")
    names.return_type.should eq(Tartan::IR::Type::Nominal.new("Array", [Tartan::IR::Type::StringTy.new]))
    pair = converter_signature(result, "Calc#pair")
    pair.return_type.should eq(Tartan::IR::Type::Tuple.new([
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Type::StringTy.new,
    ]))

    loaded = Tartan::Contracts::Declarations.from_json(result.document)
    loaded.lookup("Calc", "answer", false).should_not be_nil
    loaded.lookup("Calc", "build", true).should_not be_nil
  end

  it "converts RBS procedure types, block clauses and absolute scoped generics" do
    result = Tartan::Contracts::Converter.convert_paths([declaration_fixture("block_types.rbs")])
    result.diagnostics.should be_empty

    init = converter_signature(result, "Parser::Engine#initialize")
    init.params.first.kind.should eq(Tartan::Contracts::Declarations::Kind::Optional)
    init.params.first.type.should eq(Tartan::IR::Type::Union.new([
      Tartan::IR::Type::Proc.new([
        Tartan::IR::Type::Nominal.new("Parser::Diagnostic"),
      ], Tartan::IR::Type::Top.new),
      Tartan::IR::Type::NilTy.new,
    ]).normalize)

    each = converter_signature(result, "Parser::Engine#each")
    each.params.should be_empty
    each.return_type.should eq(Tartan::IR::Type::Top.new)
    each.block.should eq(Tartan::IR::Type::Proc.new([
      Tartan::IR::Type::IntTy.new,
    ], Tartan::IR::Type::Top.new))
    maybe = converter_signature(result, "Parser::Engine#maybe")
    maybe.params.should be_empty
    maybe.return_type.should eq(Tartan::IR::Type::Top.new)
    maybe.block.should eq(Tartan::IR::Type::Union.new([
      Tartan::IR::Type::Proc.new([
        Tartan::IR::Type::StringTy.new,
      ], Tartan::IR::Type::Top.new),
      Tartan::IR::Type::NilTy.new,
    ]).normalize)

    column = converter_signature(result, "Parser::Engine#column_range")
    column.return_type.should eq(Tartan::IR::Type::Nominal.new("Range", [Tartan::IR::Type::IntTy.new]))
    diagnostic = converter_signature(result, "Parser::Engine#diagnostic")
    diagnostic.params.first.type.should eq(Tartan::IR::Type::StringTy.new)
    diagnostic.return_type.should eq(Tartan::IR::Type::Nominal.new("Parser::Diagnostic"))
    callback = converter_signature(result, "Parser::Engine#callback")
    callback.params.first.type.should eq(Tartan::IR::Type::Proc.new([
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Type::Union.new([Tartan::IR::Type::StringTy.new, Tartan::IR::Type::NilTy.new]).normalize,
    ], Tartan::IR::Type::BoolTy.new))
    callback.return_type.should eq(Tartan::IR::Type::IntTy.new)

    loaded = Tartan::Contracts::Declarations.from_json(result.document)
    reloaded = loaded.lookup("Parser::Engine", "callback", false)
    reloaded.should_not be_nil
    reloaded.try(&.params.first.type).should eq(callback.params.first.type)
    reloaded_each = loaded.lookup("Parser::Engine", "each", false)
    reloaded_each.should_not be_nil
    reloaded_each.try(&.block).should eq(each.block)
    reloaded_maybe = loaded.lookup("Parser::Engine", "maybe", false)
    reloaded_maybe.should_not be_nil
    reloaded_maybe.try(&.block).should eq(maybe.block)
  end

  it "still diagnoses a procedure type with an unsupported parameter type" do
    result = Tartan::Contracts::Converter.convert_source(
      "class Bad\n  def value: (^(Integer & String) -> void handler) -> void\nend\n",
      "bad_proc.rbs"
    )
    result.signatures.should be_empty
    result.diagnostics.size.should eq(1)
    result.diagnostics.first.message.should contain("intersection types are not supported")
  end

  it "converts Sorbet sigs and recovers parameter kinds from the def line" do
    result = Tartan::Contracts::Converter.convert_paths([declaration_fixture("calc.rbi")])

    result.source.should eq("sorbet")
    result.diagnostics.size.should eq(1)
    result.diagnostics.first.message.should contain("block and procedure types are not supported")
    result.signatures.any?(&.method.==("unsupported")).should be_false

    greet = converter_signature(result, "Calc#greet")
    greet.params.map(&.name).should eq(["name", "count"])
    greet.params.map(&.kind).should eq([
      Tartan::Contracts::Declarations::Kind::Required,
      Tartan::Contracts::Declarations::Kind::Optional,
    ])
    greet.return_type.should eq(Tartan::IR::Type::StringTy.new)
    names = converter_signature(result, "Calc.names")
    names.params.first.kind.should eq(Tartan::Contracts::Declarations::Kind::KeywordRest)
    names.params.first.type.should eq(Tartan::IR::Type::Nominal.new("Hash", [
      Tartan::IR::Type::SymbolTy.new,
      Tartan::IR::Type::StringTy.new,
    ]))
    names.return_type.should eq(Tartan::IR::Type::Nominal.new("Array", [Tartan::IR::Type::StringTy.new]))
    maybe = converter_signature(result, "Calc#maybe")
    maybe.params.first.kind.should eq(Tartan::Contracts::Declarations::Kind::Optional)
    maybe.params.first.type.should eq(Tartan::IR::Type::Union.new([
      Tartan::IR::Type::BoolTy.new,
      Tartan::IR::Type::NilTy.new,
    ]).normalize)
    maybe.return_type.should eq(Tartan::IR::Type::Top.new)
  end

  it "walks directories recursively and combines RBS with Sorbet" do
    with_converter_dir do |dir|
      File.write(File.join(dir, "a.rbs"), "class A\n  def value: () -> Integer\nend\n")
      File.write(File.join(dir, "nested", "b.rbi"), <<-RUBY)
        class B
          sig { returns(String) }
          def name
          end
        end
        RUBY

      result = Tartan::Contracts::Converter.convert_paths([dir])
      result.source.should eq("rbs+sorbet")
      result.signatures.map(&.symbol).should eq(["A#value", "B#name"])
      result.success?.should be_true
    end
  end

  it "maps the lowercase string and int RBS aliases to primitive types" do
    result = Tartan::Contracts::Converter.convert_source(
      "class Drift\n  def label: (string? sep) -> String\n  def slot: (int n) -> Integer\nend\n",
      "drift.rbs"
    )
    label = converter_signature(result, "Drift#label")
    label.params.first.type.should eq(Tartan::IR::Type::Union.new([
      Tartan::IR::Type::NilTy.new,
      Tartan::IR::Type::StringTy.new,
    ]).normalize)
    slot = converter_signature(result, "Drift#slot")
    slot.params.first.type.should eq(Tartan::IR::Type::IntTy.new)
  end

  it "expands type aliases and turns interfaces into untyped" do
    source = <<-RBS
      class Doc
        type value = String | Integer
        interface _Reader
          def read: () -> String
        end
        def label: (value input) -> value
        def read: () -> _Reader
      end
      RBS
    result = Tartan::Contracts::Converter.convert_source(source, "doc.rbs")
    label = converter_signature(result, "Doc#label")
    union = Tartan::IR::Type::Union.new([
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Type::StringTy.new,
    ]).normalize
    label.params.first.type.should eq(union)
    label.return_type.should eq(union)
    converter_signature(result, "Doc#read").return_type.should eq(Tartan::IR::Type::Top.new)
  end

  it "expands aliases declared in another file and stops recursive aliases" do
    with_converter_dir do |dir|
      File.write(File.join(dir, "aliases.rbs"), <<-RBS)
        module MultiXML
          type xmlValue = String
          type xmlHash = Hash[String, xmlValue]
          type loop = loop
        end
        RBS
      File.write(File.join(dir, "parser.rbs"), <<-RBS)
        module MultiXML
          class Parser
            def parse: () -> xmlHash
            def looped: () -> loop
          end
        end
        RBS
      result = Tartan::Contracts::Converter.convert_paths([dir])
      result.success?.should be_true
      parse = converter_signature(result, "MultiXML::Parser#parse")
      parse.return_type.should eq(Tartan::IR::Type::Nominal.new("Hash", [
        Tartan::IR::Type::StringTy.new,
        Tartan::IR::Type::StringTy.new,
      ]))
      converter_signature(result, "MultiXML::Parser#looped").return_type.should eq(Tartan::IR::Type::Top.new)
    end
  end

  it "qualifies relative class names inside a reopened namespace" do
    source = <<-RBS
      module Prime
        class PseudoPrimeGenerator
          def succ: () -> Integer
        end
      end
      module Prime
        def self.prime?: (Integer value, PseudoPrimeGenerator generator) -> bool
      end
      module Integer
        def prime_division: () -> Prime::PseudoPrimeGenerator
      end
      RBS
    result = Tartan::Contracts::Converter.convert_source(source, "prime.rbs")
    prime = converter_signature(result, "Prime.prime?")
    prime.params[1].type.should eq(Tartan::IR::Type::Nominal.new("Prime::PseudoPrimeGenerator"))
    converter_signature(result, "Integer#prime_division").params.should be_empty
  end

  it "maps generic parameters to untyped and resolves self to the owner" do
    source = <<-RBS
      class Bag[E]
        def find: (E item) -> Array[E]
        def copy: () -> self
      end
      module Gem
        class Requirement
          def self.create: (String input) -> self
        end
      end
      class Integer
        def prime_division: () -> Integer
      end
      RBS
    result = Tartan::Contracts::Converter.convert_source(source, "generic.rbs")
    find = converter_signature(result, "Bag#find")
    find.params.first.type.should eq(Tartan::IR::Type::Top.new)
    find.return_type.should eq(Tartan::IR::Type::Nominal.new("Array", [Tartan::IR::Type::Top.new]))
    converter_signature(result, "Bag#copy").return_type.should eq(Tartan::IR::Type::Nominal.new("Bag"))
    converter_signature(result, "Gem::Requirement.create").return_type.should eq(
      Tartan::IR::Type::Nominal.new("Gem::Requirement")
    )
    converter_signature(result, "Integer#prime_division").return_type.should eq(Tartan::IR::Type::IntTy.new)
  end

  it "reports unsupported types without widening them to untyped" do
    result = Tartan::Contracts::Converter.convert_source("class Bad\n  def value: () -> (Integer & String)\nend\n", "bad.rbs")
    result.signatures.should be_empty
    result.diagnostics.size.should eq(1)
    result.diagnostics.first.file.should eq("bad.rbs")
    result.diagnostics.first.line.should eq(2)
    result.document.should contain("\"methods\":[]")
  end

  it "keeps keyword parameters, skips interfaces and diagnoses repeated names" do
    source = <<-RBS
      class Calc
        def open: (String name, mode: String) -> Integer
        def bad: (Integer mode, mode: String) -> Integer
        interface _Hidden
          def ignored: () -> String
        end
      end
      RBS
    result = Tartan::Contracts::Converter.convert_source(source, "shapes.rbs")
    open = converter_signature(result, "Calc#open")
    open.params.map(&.kind).should eq([
      Tartan::Contracts::Declarations::Kind::Required,
      Tartan::Contracts::Declarations::Kind::Keyword,
    ])
    result.signatures.any?(&.method.==("ignored")).should be_false
    result.diagnostics.size.should eq(1)
    result.diagnostics.first.message.should contain("parameter mode is repeated")
    loaded = Tartan::Contracts::Declarations.from_json(result.document)
    loaded.lookup("Calc", "open", false).should_not be_nil
  end

  it "renders the supported fragment back into text the loader accepts" do
    types = [
      Tartan::IR::Type::Bot.new,
      Tartan::IR::Type::Top.new,
      Tartan::IR::Type::NilTy.new,
      Tartan::IR::Type::BoolTy.new,
      Tartan::IR::Type::IntTy.new,
      Tartan::IR::Type::FloatTy.new,
      Tartan::IR::Type::StringTy.new,
      Tartan::IR::Type::SymbolTy.new,
      Tartan::IR::Type::SelfTy.new,
      Tartan::IR::Type::Union.new([Tartan::IR::Type::StringTy.new, Tartan::IR::Type::NilTy.new]),
      Tartan::IR::Type::Nominal.new("Array", [Tartan::IR::Type::IntTy.new]),
      Tartan::IR::Type::Nominal.new("Hash", [Tartan::IR::Type::SymbolTy.new, Tartan::IR::Type::IntTy.new]),
      Tartan::IR::Type::Tuple.new([Tartan::IR::Type::IntTy.new, Tartan::IR::Type::StringTy.new]),
      Tartan::IR::Type::Proc.new([Tartan::IR::Type::IntTy.new], Tartan::IR::Type::StringTy.new),
      Tartan::IR::Type::Proc.new([
        Tartan::IR::Type::IntTy.new,
        Tartan::IR::Type::Union.new([Tartan::IR::Type::StringTy.new, Tartan::IR::Type::NilTy.new]),
      ], Tartan::IR::Type::Top.new),
      Tartan::IR::Type::Nominal.new("Array", [
        Tartan::IR::Type::Union.new([Tartan::IR::Type::StringTy.new, Tartan::IR::Type::NilTy.new]),
      ]),
    ]

    types.each do |type|
      text = Tartan::Contracts::Converter::TypeText.render(type)
      parsed = Tartan::Contracts::TypeParser.parse(text)
      parsed.normalize.to_lean.should eq(type.normalize.to_lean)
    end
  end

  it "writes the document and diagnostics through the CLI" do
    output = IO::Memory.new
    error = IO::Memory.new
    code = Tartan::CLI.run(["declarations", declaration_fixture("calc.rbs")], output, error)
    code.should eq(1)
    error.to_s.should contain("intersection types are not supported")
    JSON.parse(output.to_s)["schema_version"].should eq(1)
  end

  it "writes a clean document to a file" do
    path = File.join(Dir.tempdir, "tartan-declarations-#{Process.pid}.json")
    output = IO::Memory.new
    error = IO::Memory.new
    code = Tartan::CLI.run(["declarations", "--output", path, declaration_fixture("big_decimal_util.rbs")], output, error)
    code.should eq(0)
    error.to_s.should be_empty
    JSON.parse(File.read(path))["methods"].as_a.size.should be > 1
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "resolves nested, compact and absolute owners to canonical names" do
    source = <<-RBS
      module Outer
        class Inner
          def answer: () -> Integer
        end
      end
      module Outer
        class Compact::Leaf
          def value: () -> String
        end
      end
      class ::Absolute::Thing
        def flag: () -> bool
      end
      RBS
    result = Tartan::Contracts::Converter.convert_source(source, "owners.rbs")
    result.success?.should be_true
    result.signatures.map(&.symbol).sort!.should eq([
      "Absolute::Thing#flag",
      "Outer::Compact::Leaf#value",
      "Outer::Inner#answer",
    ])
  end

  it "merges reopened owners and diagnoses conflicting signatures" do
    with_converter_dir do |dir|
      File.write(File.join(dir, "a.rbs"), "class Calc\n  def answer: () -> Integer\nend\n")
      File.write(File.join(dir, "b.rbs"), "class Calc\n  def answer: () -> Integer\n  def label: () -> String\nend\n")
      result = Tartan::Contracts::Converter.convert_paths([dir])
      result.success?.should be_true
      result.signatures.map(&.symbol).sort!.should eq(["Calc#answer", "Calc#label"])

      File.write(File.join(dir, "c.rbs"), "class Calc\n  def answer: () -> String\nend\n")
      conflict = Tartan::Contracts::Converter.convert_paths([dir])
      conflict.success?.should be_false
      conflict.diagnostics.map(&.message).should contain("conflicting declaration for Calc#answer")
    end
  end

  it "diagnoses a top-level RBS def instead of guessing an owner" do
    result = Tartan::Contracts::Converter.convert_source("def answer: () -> Integer\n", "top.rbs")
    result.success?.should be_false
    result.signatures.should be_empty
    result.diagnostics.first.message.should contain("top-level def")
  end

  it "emits a byte-identical document for semantically equivalent RBS layouts" do
    layouts = [
      "module Outer\n  class Inner\n    def answer: () -> Integer\n  end\nend\n",
      "class Outer::Inner\n  def answer: () -> Integer\nend\n",
      "module Outer\n  class ::Outer::Inner\n    def answer: () -> Integer\n  end\nend\n",
    ]
    documents = layouts.map do |source|
      Tartan::Contracts::Converter.convert_source(source, "layout.rbs").document
    end
    documents.uniq.size.should eq(1)

    with_converter_dir do |dir|
      File.write(File.join(dir, "a.rbs"), "class Calc\n  def zeta: () -> Integer\n  def alpha: () -> Integer\nend\n")
      File.write(File.join(dir, "b.rbs"), "class Calc\n  def alpha: () -> Integer\nend\n")
      split = Tartan::Contracts::Converter.convert_paths([dir])
      single = Tartan::Contracts::Converter.convert_source(
        "class Calc\n  def alpha: () -> Integer\n  def zeta: () -> Integer\nend\n",
        "single.rbs",
      )
      split.document.should eq(single.document)
      split.canonical_digest.should eq(single.canonical_digest)
    end
  end

  it "changes the raw digest but not the canonical digest when the layout is reorganized" do
    nested = Tartan::Contracts::Converter.convert_source(
      "module Outer\n  class Inner\n    def answer: () -> Integer\n  end\nend\n", "a.rbs"
    )
    compact = Tartan::Contracts::Converter.convert_source(
      "class Outer::Inner\n  def answer: () -> Integer\nend\n", "b.rbs"
    )
    nested.manifest.should_not eq(compact.manifest)
    nested.canonical_digest.should eq(compact.canonical_digest)
    changed = Tartan::Contracts::Converter.convert_source(
      "class Outer::Inner\n  def answer: () -> String\nend\n", "b.rbs"
    )
    changed.canonical_digest.should_not eq(compact.canonical_digest)
  end

  it "diagnoses overloaded RBS methods without emitting a signature" do
    source = "class Calc\n  def answer: () -> Integer\n         | () -> String\nend\n"
    result = Tartan::Contracts::Converter.convert_source(source, "overload.rbs")
    result.signatures.should be_empty
    result.diagnostics.map(&.message).should contain("method overloads are not supported")
  end

  it "rejects RBS generated by docscribe" do
    source = <<-RBS
      # Generated by docscribe-tartan. TARTAN verdicts are marked per method.
      class Calc
        def answer: () -> Integer
      end
      RBS
    result = Tartan::Contracts::Converter.convert_source(source, "generated.rbs")
    result.signatures.should be_empty
    result.diagnostics.first.message.should contain("docscribe")
    result.document.should contain("\"methods\":[]")
  end

  it "writes a provenance manifest alongside the document" do
    with_converter_dir do |dir|
      path = File.join(dir, "calc.rbs")
      File.write(path, "class Calc\n  def answer: () -> Integer\nend\n")
      output = IO::Memory.new
      error = IO::Memory.new
      document_path = File.join(dir, "calc.json")
      manifest_path = File.join(dir, "calc.manifest.json")
      code = Tartan::CLI.run(
        ["declarations", path, "-o", document_path, "--manifest", manifest_path],
        output,
        error,
      )
      code.should eq(0)
      manifest = JSON.parse(File.read(manifest_path))
      manifest["schema_version"].should eq(1)
      manifest["converter_version"].to_s.should start_with("tartan ")
      manifest["canonical_digest"].as_s.size.should eq(64)
      manifest["sources"].as_a.size.should eq(1)
      manifest["sources"][0]["path"].should eq(path)
      manifest["sources"][0]["kind"].should eq("rbs")
      manifest["sources"][0]["sha256"].as_s.size.should eq(64)
      loaded = Tartan::Contracts::Declarations.from_json(File.read(document_path))
      loaded.size.should eq(1)
    end
  end

  it "rejects a missing path and an unknown option" do
    output = IO::Memory.new
    error = IO::Memory.new
    Tartan::CLI.run(["declarations", "/no/such/declarations.rbs"], output, error).should eq(2)
    error.to_s.should contain("no such declaration path")
    error.clear
    Tartan::CLI.run(["declarations", "--bogus", declaration_fixture("calc.rbs")], output, error).should eq(2)
    error.to_s.should contain("unknown option --bogus")
  end
end

describe "RBS converter integration" do
  # The fixture is bigdecimal 4.1.2 sig/big_decimal_util.rbs and the to_d body
  # from its lib/bigdecimal/util.rb, used to check a real gem signature file
  # against the method it describes.
  it "converts a real gem signature file" do
    result = Tartan::Contracts::Converter.convert_paths([declaration_fixture("big_decimal_util.rbs")])
    result.success?.should be_true
    result.signatures.map(&.symbol).should contain("BigDecimal#to_d")
    loaded = Tartan::Contracts::Declarations.from_json(result.document)
    loaded.lookup("BigDecimal", "to_d", false).should_not be_nil
  end

  it "verifies a real gem method against the converted document" do
    source = declaration_fixture("bigdecimal_to_d.rb")
    converted = Tartan::Contracts::Converter.convert_paths([declaration_fixture("big_decimal_util.rbs")])
    declarations = Tartan::Contracts::Declarations.from_json(converted.document)
    translated = Tartan::Frontends.translate_file(source, declarations)
    method = translated.methods.find!(&.name.==("to_d"))
    method.return_type.normalize.should eq(Tartan::IR::Type::Nominal.new("BigDecimal"))

    pending!("lake is not on PATH") unless Process.find_executable("lake")
    outcome = Tartan::Verify.file(source, declarations)
    entry = outcome.entries.find!(&.symbol.==("BigDecimal#to_d"))
    entry.report.verdict.should eq(Tartan::Diagnostics::Verdict::Proven)
  end
end
