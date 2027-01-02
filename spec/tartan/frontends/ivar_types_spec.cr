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

private def buffer_with(source_methods : String) : String
  <<-RUBY
    class Buffer
      def initialize
        @source = nil
      end

      def reset
        @source = ""
      end

      #{source_methods}
    end
    RUBY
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

describe "instance variable narrowing" do
  it "narrows a field after a guard that raises" do
    source = buffer_with(<<-RUBY)
      def guard
        if @source.nil?
          raise "missing"
        end
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(Tartan::IR::Type::StringTy.new)
  end

  it "narrows a field in the truthy arm of a field test" do
    source = buffer_with(<<-RUBY)
      def load
        if @source
          @source
        else
          "x"
        end
      end
      RUBY
    ivar_method(source, "load").body.static_type.normalize.should eq(Tartan::IR::Type::StringTy.new)
  end

  it "keeps the narrow through an early return" do
    source = buffer_with(<<-RUBY)
      def load
        return nil if @source.nil?
        @source
      end
      RUBY
    ivar_method(source, "load").body.static_type.normalize.should eq(Tartan::IR::Type::StringTy.new)
  end

  it "drops the narrow after a write to the field" do
    source = buffer_with(<<-RUBY)
      def guard
        if @source.nil?
          raise "missing"
        end
        @source = nil
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(Tartan::IR::Type::NilTy.new)
  end

  it "drops the narrow after a self setter write" do
    source = buffer_with(<<-RUBY)
      def guard
        if @source.nil?
          raise "missing"
        end
        self.source = nil
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(Tartan::IR::Type::NilTy.new)
  end

  it "drops the narrow after a call that may mutate the receiver" do
    source = buffer_with(<<-RUBY)
      def guard
        if @source.nil?
          raise "missing"
        end
        helper()
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(nil_or_string)
  end

  it "does not keep the narrow when the guard branch can fall through" do
    source = buffer_with(<<-RUBY)
      def guard
        if @source.nil?
          helper()
        end
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(nil_or_string)
  end

  it "keeps the narrow after a same-file helper that leaves the field alone" do
    source = buffer_with(<<-RUBY)
      def helper
        "ok"
      end

      def guard
        if @source.nil?
          raise "missing"
        end
        helper()
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(Tartan::IR::Type::StringTy.new)
  end

  it "keeps the narrow after a same-file helper that only reads the field" do
    source = buffer_with(<<-RUBY)
      def helper
        @source
      end

      def guard
        if @source.nil?
          raise "missing"
        end
        helper()
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(Tartan::IR::Type::StringTy.new)
  end

  it "keeps the narrow through a chain of same-file helpers" do
    source = buffer_with(<<-RUBY)
      def helper
        leaf()
      end

      def leaf
        "ok"
      end

      def guard
        if @source.nil?
          raise "missing"
        end
        helper()
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(Tartan::IR::Type::StringTy.new)
  end

  it "drops the narrow after a same-file helper that writes the field" do
    source = buffer_with(<<-RUBY)
      def helper
        @source = nil
      end

      def guard
        if @source.nil?
          raise "missing"
        end
        helper()
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(nil_or_string)
  end

  it "drops the narrow after a same-file helper that writes the field with op-assign" do
    source = buffer_with(<<-RUBY)
      def helper
        @source ||= "later"
      end

      def guard
        if @source.nil?
          raise "missing"
        end
        helper()
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(nil_or_string)
  end

  it "drops the narrow after a same-file helper that writes the field through a setter" do
    source = buffer_with(<<-RUBY)
      def helper
        self.source = nil
      end

      def guard
        if @source.nil?
          raise "missing"
        end
        helper()
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(nil_or_string)
  end

  it "drops the narrow after a same-file helper that calls an unknown method" do
    source = buffer_with(<<-RUBY)
      def helper
        unknown_method()
      end

      def guard
        if @source.nil?
          raise "missing"
        end
        helper()
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(nil_or_string)
  end

  it "drops the narrow after a same-file helper that passes self out" do
    source = buffer_with(<<-RUBY)
      def helper
        hand_off(self)
      end

      def hand_off(value)
        value
      end

      def guard
        if @source.nil?
          raise "missing"
        end
        helper()
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(nil_or_string)
  end

  it "drops the narrow after a same-file helper whose block writes the field" do
    source = buffer_with(<<-RUBY)
      def helper
        run_block do
          @source = nil
        end
      end

      def run_block
        nil
      end

      def guard
        if @source.nil?
          raise "missing"
        end
        helper()
        @source
      end
      RUBY
    ivar_method(source, "guard").body.static_type.normalize.should eq(nil_or_string)
  end
end
