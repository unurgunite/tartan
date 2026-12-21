require "../spec_helper"
require "../support/fidelity_harness"

describe "source-to-IR fidelity harness" do
  it "keeps branch narrowing, calls and both arms" do
    source = <<-RUBY
      class Sample
        def check(value)
          if value.is_a?(Integer)
            1 + 2
          else
            "text"
          end
        end
      end
      RUBY
    expected = [
      "method Sample#check params=[value:top] return=int|string inferred=int|string",
      "  branch isa test=int",
      "    subject",
      "      var value:top",
      "    then",
      "      call Int32#+ -> int",
      "        arg",
      "          lit 2:int",
      "    else",
      "      lit \"text\":string",
    ]
    Tartan::SpecSupport::FidelityHarness.missing(
      Tartan::Frontends::Ruby::Frontend.translate(source, "fidelity.rb"),
      expected,
    ).should be_empty
  end

  it "keeps blocks, exceptions, loops and multiple assignment" do
    source = <<-RUBY
      class Sample
        def block
          [1, 2].map { |n| n + 1 }
        end

        def rescue_case
          begin
            1 + 2
          rescue => error
            error
          end
        end

        def loop_case
          while true
            1 + 2
          end
        end

        def multi
          a, b = 1, 2
          a + b
        end
      end
      RUBY
    expected = [
      "method Sample#block params=[] return=Array[int] inferred=Array[int]",
      "  call Tartan.Ty.nominal \"Array\" [Tartan.Ty.intTy]#map -> Array[int]",
      "      call Int32#+ -> int",
      "method Sample#rescue_case params=[] return=Exception|int inferred=Exception|int",
      "  rescue var=error exception=Exception",
      "    body",
      "      call Int32#+ -> int",
      "    handler",
      "      var error:Exception",
      "method Sample#loop_case params=[] return=int|nil inferred=int|nil",
      "  loop",
      "    condition",
      "      lit true:bool",
      "    body",
      "      call Int32#+ -> int",
      "method Sample#multi params=[] return=int inferred=int",
      "  seq",
      "    seq",
      "      assign a",
      "      assign b",
      "    call Int32#+ -> int",
    ]
    result = Tartan::Frontends::Ruby::Frontend.translate(source, "fidelity.rb")
    missing = Tartan::SpecSupport::FidelityHarness.missing(result, expected)
    missing.should be_empty
  end

  it "catches a dropped branch, widened type or dropped call" do
    source = <<-RUBY
      class Sample
        def label(value)
          if value.is_a?(String)
            "none"
          else
            "some"
          end
        end
      end
      RUBY
    expected = [
      "method Sample#label params=[value:top] return=string inferred=string",
      "  branch isa test=string",
      "      lit \"none\":string",
      "      lit \"some\":string",
    ]
    original = Tartan::Frontends::Ruby::Frontend.translate(source, "fidelity.rb")
    Tartan::SpecSupport::FidelityHarness.missing(original, expected).should be_empty

    dropped_branch = "class Sample\n  def label(value)\n    \"none\"\n  end\nend\n"
    Tartan::SpecSupport::FidelityHarness.missing(
      Tartan::Frontends::Ruby::Frontend.translate(dropped_branch, "fidelity.rb"),
      expected,
    ).should contain("  branch isa test=string")

    widened = "class Sample\n  def label(value)\n    value\n  end\nend\n"
    Tartan::SpecSupport::FidelityHarness.missing(
      Tartan::Frontends::Ruby::Frontend.translate(widened, "fidelity.rb"),
      expected,
    ).should contain("method Sample#label params=[value:top] return=string inferred=string")

    dropped_call = "class Sample\n  def call\n    1\n  end\nend\n"
    call_expected = ["method Sample#call params=[] return=int inferred=int", "  call Int32#+ -> int"]
    Tartan::SpecSupport::FidelityHarness.missing(
      Tartan::Frontends::Ruby::Frontend.translate(dropped_call, "fidelity.rb"),
      call_expected,
    ).should contain("  call Int32#+ -> int")
  end

  it "catches a dropped branch even when the return type still proves" do
    source = <<-RUBY
      class Sample
        def label
          if true
            "none"
          else
            "some"
          end
        end
      end
      RUBY
    expected = [
      "method Sample#label params=[] return=string inferred=string",
      "  branch truthy test=-",
      "      lit \"none\":string",
      "      lit \"some\":string",
    ]
    original = Tartan::Frontends::Ruby::Frontend.translate(source, "fidelity.rb")
    Tartan::SpecSupport::FidelityHarness.missing(original, expected).should be_empty
    collapsed = "class Sample\n  def label\n    \"none\"\n  end\nend\n"
    result = Tartan::Frontends::Ruby::Frontend.translate(collapsed, "fidelity.rb")
    result.methods.first.return_type.should eq(Tartan::IR::Type::StringTy.new)
    Tartan::SpecSupport::FidelityHarness.missing(result, expected).should contain("  branch truthy test=-")
  end

  it "checks the existing Crystal and Ruby corpus" do
    root = File.expand_path("../../corpus", __DIR__)
    expectations = {
      "crystal/cutoff_block.cr" => [
        "cutoff cutoff.unsupported_syntax collect",
      ],
      "crystal/cutoff_untyped.cr" => [
        "cutoff cutoff.missing_contract echo",
      ],
      "crystal/proven_nil.cr" => [
        "method label params=[value:nil|string] return=string inferred=string",
        "  branch isnil test=nil",
        "      lit \"none\":string",
        "      var value:string",
      ],
      "crystal/proven_refl.cr" => [
        "method refl params=[] return=int inferred=int",
        "  call Int32#+ -> int",
      ],
      "crystal/proven_widen.cr" => [
        "method widen params=[] return=int|string inferred=int",
        "  call Int32#+ -> int",
      ],
      "crystal/unproven_narrow.cr" => [
        "method narrow params=[] return=int inferred=string",
        "  lit \"text\":string",
      ],
      "crystal/unproven_return.cr" => [
        "method wrong params=[] return=string inferred=int",
        "  call Int32#+ -> int",
      ],
      "ruby/proven_block.rb" => [
        "method Calc#doubled params=[] return=Array[int] inferred=Array[int]",
        "  call Tartan.Ty.nominal \"Array\" [Tartan.Ty.intTy]#map -> Array[int]",
      ],
      "ruby/proven_multi_write.rb" => [
        "method Calc#split_up params=[] return=Array[int] inferred=Array[int]",
        "  seq",
        "    assign first",
        "    assign second",
      ],
      "ruby/proven_refl.rb" => [
        "method Calc#refl params=[] return=int inferred=int",
        "  call Int32#+ -> int",
      ],
    }
    expectations.each do |relative, expected|
      result = Tartan::Frontends.translate_file(File.join(root, relative))
      missing = Tartan::SpecSupport::FidelityHarness.missing(result, expected)
      missing.should be_empty
    end
  end
end
