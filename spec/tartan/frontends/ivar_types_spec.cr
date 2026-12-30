require "../../spec_helper"

private def ivar_translate(source : String) : Array(Tartan::IR::Method)
  Tartan::Frontends::Ruby::Frontend.translate(source, "ivar.rb").methods
end

private def ivar_method(source : String, name : String) : Tartan::IR::Method
  ivar_translate(source).find! { |method| method.name == name }
end

private def ivar_declarations(symbol : String, return_type : String) : Tartan::Contracts::Declarations::Set
  owner, method = symbol.split("#")
  json = %({"schema_version":1,"source":"rbs","methods":[{"owner":"#{owner}","method":"#{method}","class_method":false,"params":[],"return_type":"#{return_type}"}]})
  Tartan::Contracts::Declarations.from_json(json)
end

private def nil_or_string : Tartan::IR::Type
  Tartan::IR::Type::Union.new([
    Tartan::IR::Type::NilTy.new,
    Tartan::IR::Type::StringTy.new,
  ]).normalize
end

describe "instance variable types across methods" do
  it "sees a write made in a method defined after the reader" do
    source = <<-RUBY
      class Cache
        def value
          @value
        end

        def initialize
          @value = nil
        end

        def reset
          @value = "first"
        end
      end
      RUBY
    ivar_method(source, "value").body.static_type.normalize.should eq(nil_or_string)
  end

  it "sees a write made through a self setter" do
    source = <<-RUBY
      class Buffer
        def initialize
          @source = nil
        end

        def reset
          self.source = "text"
        end

        def source
          @source
        end
      end
      RUBY
    ivar_method(source, "source").body.static_type.normalize.should eq(nil_or_string)
  end

  it "treats a field written with an untyped value as unknown instead of nil" do
    source = <<-RUBY
      class Buffer
        def initialize(input)
          @source = input
        end

        def source
          @source
        end
      end
      RUBY
    ivar_method(source, "source").body.static_type.normalize.should eq(Tartan::IR::Type::Top.new)
  end

  it "leaves a field the constructor never sets unknown" do
    source = <<-RUBY
      class Flag
        def enable!
          @disabled = false
        end

        def disabled?
          @disabled
        end
      end
      RUBY
    ivar_method(source, "disabled?").body.static_type.normalize.should eq(Tartan::IR::Type::Top.new)
  end

  it "still refutes a real mismatch from a typed field" do
    source = <<-RUBY
      class Counter
        def initialize
          @count = 0
        end

        def bump
          @count = 1
        end

        def count
          @count
        end
      end
      RUBY
    declarations = ivar_declarations("Counter#count", "String")
    outcome = Tartan::Verify.source(source, "counter.rb", declarations, lake: nil)
    entry = outcome.entries.find! { |candidate| candidate.symbol == "Counter#count" }
    entry.report.verdict.should eq(Tartan::Diagnostics::Verdict::Refuted)
  end
end
