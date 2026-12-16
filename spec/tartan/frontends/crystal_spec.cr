require "../../spec_helper"

private def translate_source(source : String, file : String = "sample.cr")
  Tartan::Frontends::Crystal::Frontend.translate(source, file)
end

private def single_method(source : String) : Tartan::IR::Method
  result = translate_source(source)
  result.methods.size.should eq(1)
  result.methods.first
end

private def int_type
  Tartan::IR::Type::IntTy.new
end

private def string_type
  Tartan::IR::Type::StringTy.new
end

describe Tartan::Frontends::Crystal::Frontend do
  it "translates a declared method with parameters" do
    method = single_method("def bump(value : Int32) : Int32\n  value + 1\nend")
    method.name.should eq("bump")
    method.params.first.name.should eq("value")
    method.params.first.type.should eq(int_type)
    method.return_type.should eq(int_type)
    method.body.should be_a(Tartan::IR::Call)
  end

  it "infers the return type from the body when it is not declared" do
    single_method("def bump(value : Int32)\n  value + 1\nend").return_type.should eq(int_type)
    single_method("def same(a : Int32, b : Int32)\n  a == b\nend")
      .return_type.should eq(Tartan::IR::Type::BoolTy.new)
  end

  it "maps string operations onto the IR type algebra" do
    result = translate_source("def shout(text : String) : String\n  text.upcase\nend")
    result.cutoffs.should be_empty
    result.methods.first.return_type.should eq(string_type)
  end

  it "records a premise when a call result is unknown" do
    result = translate_source("def odd(x : String) : String\n  x.frobnicate\nend")
    method = result.methods.first
    result.cutoffs.should be_empty
    method.hypotheses.size.should eq(1)
    method.hypotheses.first.symbol.should contain("frobnicate")
    # Nothing is known about the result, so the premise assumes the declared type.
    method.body.as(Tartan::IR::Call).return_type.should eq(Tartan::IR::Type::StringTy.new)
    method.hypotheses.first.lean_prop.should contain("Tartan.Ty.stringTy")
  end

  it "narrows a nilable local inside a nil? branch" do
    source = "def label(value : String?) : String\n  if value.nil?\n    \"none\"\n  else\n    value\n  end\nend"
    method = single_method(source)
    branch = method.body.as(Tartan::IR::Branch)
    branch.predicate.should eq(Tartan::IR::Predicate::IsNil)
    branch.test_type.should eq(Tartan::IR::Type::NilTy.new)
    branch.else_branch.as(Tartan::IR::Var).static_type.should eq(string_type)
  end

  it "resolves a call to a method declared in the same file" do
    source = "def helper(y : Int32) : Int32\n  y\nend\ndef caller(x : Int32) : Int32\n  helper(x)\nend"
    result = translate_source(source)
    call = result.methods.last.body.as(Tartan::IR::Call)
    call.callee.should eq("helper")
    call.return_type.should eq(int_type)
    result.cutoffs.should be_empty
  end

  it "attaches source spans from the compiler locations" do
    method = single_method("def bump(value : Int32) : Int32\n  value + 1\nend")
    span = method.span.as(Tartan::IR::SourceSpan)
    span.file.should eq("sample.cr")
    span.start_line.should eq(1)
  end

  it "keeps a branch whose condition is neither is_a? nor nil?" do
    method = single_method("def f(flag : Bool) : Int32\n  if flag\n    1\n  else\n    2\n  end\nend")
    body = method.body.as(Tartan::IR::Branch)
    body.predicate.should eq(Tartan::IR::Predicate::Truthy)
    body.test_type.should be_nil
    # Both sides are Int, so the union collapses once it is normalized.
    method.body.static_type.normalize.should eq(Tartan::IR::Type::IntTy.new)
  end

  it "turns constructs outside the supported subset into per-method cutoffs" do
    sources = {
      "def f(x : Int32 = 1) : Int32\n  x\nend"                     => /default parameter/,
      "def f(xs : Array(Int32)) : Int32\n  xs.each { |x| x }\nend" => /blocks/,
    }
    sources.each do |source, message|
      result = translate_source(source)
      result.methods.should be_empty
      result.cutoffs.size.should eq(1)
      result.cutoffs.first.message.should match(message)
    end
  end

  it "keeps translating the other methods when one is cut off" do
    result = translate_source("def ok : Int32\n  1 + 2\nend\ndef bad(x) : Int32\n  x\nend")
    result.methods.map(&.name).should eq(["ok"])
    result.cutoffs.size.should eq(1)
    result.cutoffs.first.reason.should eq(Tartan::IR::CutoffReason::MissingContract)
    result.cutoffs.first.symbol.should eq("bad")
  end

  # The Crystal compiler implements these methods itself, so an empty body is
  # not a body: reading it as `nil` refuted a declaration nobody checked.
  it "cuts off a declared method whose body is implemented by the compiler" do
    result = translate_source("def crystal_type_id : Int32\nend\ndef ok : Int32\n  1\nend")
    result.methods.map(&.name).should eq(["ok"])
    result.cutoffs.size.should eq(1)
    result.cutoffs.first.symbol.should eq("crystal_type_id")
    result.cutoffs.first.message.should match(/without a body/)

    # An empty body that is really `nil` stays a body of type `Nil`.
    nil_body = single_method("def reset : Nil\nend")
    nil_body.return_type.should eq(Tartan::IR::Type::NilTy.new)
  end

  it "reports a parse error instead of crashing" do
    expect_raises(Tartan::Frontends::Syntax::ParseError) do
      translate_source("def f(")
    end
  end
  it "ignores requires, annotations and lib bindings and keeps private methods" do
    source = <<-CR
      require "json"

      @[AlwaysInline]
      private def hidden : Int32
        1
      end

      def public : Int32
        hidden
      end

      lib LibC
        fun abs(x : Int32) : Int32
      end
      CR
    result = translate_source(source)
    result.cutoffs.should be_empty
    result.file_cutoffs.should be_empty
    result.methods.map(&.name).should eq(["hidden", "public"])
    result.methods.last.return_type.should eq(int_type)
  end
end
