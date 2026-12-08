require "../../spec_helper"

private def translate_source(source : String, file : String = "sample.rb")
  Tartan::Frontends::Ruby::Frontend.translate(source, file)
end

private def single_method(source : String) : Tartan::IR::Method
  result = translate_source(source)
  result.methods.size.should eq(1)
  result.methods.first
end

private def int_type
  Tartan::IR::Type::IntTy.new
end

private def top_type
  Tartan::IR::Type::Top.new
end

describe Tartan::Frontends::Ruby::Frontend do
  it "translates a method and infers its return type" do
    method = single_method("def label\n  1 + 2\nend")
    method.name.should eq("label")
    method.params.should be_empty
    method.return_type.should eq(int_type)
    method.body.should be_a(Tartan::IR::Call)
  end

  it "treats an untyped parameter as top" do
    method = single_method("def label(value)\n  value\nend")
    method.params.first.name.should eq("value")
    method.params.first.type.should eq(top_type)
  end

  it "keeps the owner and the class-method flag" do
    result = translate_source(<<-RUBY)
      class Counter
        def label
          1
        end

        def self.build
          2
        end
      end
      RUBY
    result.methods.map(&.symbol).should eq(["Counter#label", "Counter.build"])
    result.methods.last.class_method?.should be_true
  end

  it "qualifies a nested type" do
    result = translate_source(<<-RUBY)
      module Outer
        class Inner
          def label
            1
          end
        end
      end
      RUBY
    result.methods.first.symbol.should eq("Outer::Inner#label")
  end

  it "narrows a local inside an is_a? branch" do
    method = single_method(<<-RUBY)
      def check(value)
        if value.is_a?(Integer)
          1 + 2
        else
          3
        end
      end
      RUBY
    method.body.should be_a(Tartan::IR::Branch)
    method.return_type.should eq(int_type)
  end

  it "narrows a local inside a nil? branch" do
    method = single_method(<<-RUBY)
      def check(value)
        if value.nil?
          0
        else
          1
        end
      end
      RUBY
    branch = method.body.as(Tartan::IR::Branch)
    branch.predicate.should eq(Tartan::IR::Predicate::IsNil)
  end

  it "translates unless by swapping the branches" do
    method = single_method(<<-RUBY)
      def check(value)
        unless value.nil?
          1
        else
          0
        end
      end
      RUBY
    branch = method.body.as(Tartan::IR::Branch)
    branch.then_branch.static_type.should eq(int_type)
    branch.else_branch.static_type.should eq(int_type)
  end

  it "records a cutoff for a construct outside the subset" do
    result = translate_source(<<-RUBY)
      def each_one
        [1, 2].each { |value| value }
      end
      RUBY
    result.methods.should be_empty
    result.cutoffs.size.should eq(1)
    result.cutoffs.first.reason.should eq(Tartan::IR::CutoffReason::UnsupportedSyntax)
    result.cutoffs.first.symbol.should eq("each_one")
  end

  it "records a cutoff for a rest parameter" do
    result = translate_source("def label(*args)\n  1\nend")
    result.methods.should be_empty
    result.cutoffs.first.reason.should eq(Tartan::IR::CutoffReason::UnsupportedSyntax)
  end

  it "raises on a syntax error" do
    expect_raises(Tartan::Frontends::Syntax::ParseError) do
      translate_source("def label(\n")
    end
  end

  it "attaches spans that point back at the source" do
    method = single_method("def label\n  1 + 2\nend")
    span = method.body.span || raise "expected a span"
    span.file.should eq("sample.rb")
    span.start_line.should eq(2)
    span.start_column.should eq(3)
  end
end
