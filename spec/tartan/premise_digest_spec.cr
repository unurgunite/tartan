require "../spec_helper"

describe Tartan::PremiseDigest do
  it "selects the last definition in load order as active" do
    first = "class Calc\n  def echo(x)\n    x\n  end\nend\n"
    second = "class Calc\n  def echo(x)\n    x.to_s\n  end\nend\n"
    definitions = Tartan::PremiseDigest.active_for_sources([{"a.rb", first}, {"b.rb", second}])

    definitions.size.should eq(1)
    definitions.first.file.should eq("b.rb")
    definitions.first.symbol.should eq("Calc#echo")
    definitions.first.line.should eq(2)
  end

  it "ignores whitespace and comments but changes when the body changes" do
    plain = "class Calc\n  def echo(x)\n    x\n  end\nend\n"
    formatted = "class Calc\n  def echo( x )\n    # comment\n    x\n  end\nend\n"
    changed = "class Calc\n  def echo(x)\n    x + 1\n  end\nend\n"

    Tartan::PremiseDigest.definitions(plain).first.digest.should eq(
      Tartan::PremiseDigest.definitions(formatted).first.digest
    )
    Tartan::PremiseDigest.definitions(changed).first.digest.should_not eq(
      Tartan::PremiseDigest.definitions(plain).first.digest
    )
  end

  it "distinguishes class methods, nested owners and top-level methods" do
    source = <<-RUBY
      class A
        class B
          def self.build
            1
          end
          def run
            2
          end
        end
      end
      def top
        3
      end
      RUBY

    symbols = Tartan::PremiseDigest.definitions(source).map(&.symbol)
    symbols.should contain("A::B.build")
    symbols.should contain("A::B#run")
    symbols.should contain("Object#top")
  end
end
