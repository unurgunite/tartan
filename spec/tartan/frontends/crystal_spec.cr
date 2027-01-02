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

private def top_type
  Tartan::IR::Type::Top.new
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

  it "drops nil from a nilable local inside a truthy branch" do
    source = "def pick(value : String?) : String?\n  if value\n    value\n  else\n    nil\n  end\nend"
    branch = single_method(source).body.as(Tartan::IR::Branch)
    branch.then_branch.as(Tartan::IR::Var).static_type.should eq(string_type)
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

  it "swaps the branches of unless" do
    method = single_method("def pick(x : Int32) : Int32\n  unless x > 0\n    1\n  else\n    2\n  end\nend")
    branch = method.body.as(Tartan::IR::Branch)
    branch.predicate.should eq(Tartan::IR::Predicate::Truthy)
    branch.then_branch.as(Tartan::IR::Literal).value.should eq(2)
    branch.else_branch.as(Tartan::IR::Literal).value.should eq(1)
  end

  it "reads && and || as a choice between the two operands" do
    and_branch = single_method("def both(a : Bool, b : Bool) : Bool\n  a && b\nend")
      .body.as(Tartan::IR::Branch)
    and_branch.then_branch.as(Tartan::IR::Var).name.should eq("b")
    and_branch.else_branch.as(Tartan::IR::Var).name.should eq("a")
    or_branch = single_method("def either(a : Bool, b : Bool) : Bool\n  a || b\nend")
      .body.as(Tartan::IR::Branch)
    or_branch.then_branch.as(Tartan::IR::Var).name.should eq("a")
    or_branch.else_branch.as(Tartan::IR::Var).name.should eq("b")
  end

  it "translates a negation into a `!` call the truthy narrowing flips" do
    method = single_method("def nope(flag : Bool) : Int32\n  if !flag\n    1\n  else\n    2\n  end\nend")
    branch = method.body.as(Tartan::IR::Branch)
    branch.predicate.should eq(Tartan::IR::Predicate::Truthy)
    subject = branch.subject.as(Tartan::IR::Call)
    subject.callee.should eq("Bool#!")
    subject.args.should be_empty
    single_method("def flip(flag : Bool) : Bool\n  !flag\nend").return_type.should eq(Tartan::IR::Type::BoolTy.new)
  end

  it "translates `as` and `as?` into narrowed is_a? branches" do
    cast = single_method("def take(x : String | Int32)\n  x.as(Int32)\nend")
    branch = cast.body.as(Tartan::IR::Branch)
    branch.predicate.should eq(Tartan::IR::Predicate::IsA)
    branch.test_type.should eq(int_type)
    branch.then_branch.as(Tartan::IR::Var).static_type.normalize.should eq(int_type)
    branch.else_branch.as(Tartan::IR::Var).static_type.normalize.should eq(string_type)

    maybe = single_method("def maybe(x : String | Int32)\n  x.as?(Int32)\nend")
    nilable = maybe.body.as(Tartan::IR::Branch)
    nilable.then_branch.as(Tartan::IR::Var).static_type.normalize.should eq(int_type)
    nilable.else_branch.as(Tartan::IR::Literal).value.should be_nil
    maybe.return_type.normalize.should eq(Tartan::IR::Type::Union.new([int_type, Tartan::IR::Type::NilTy.new]).normalize)
  end

  it "still cuts off a cast whose operand is outside the subset" do
    result = translate_source("def f(xs : Array(Int32))\n  xs.map { |x| x }.as(Array(Int32))\nend")
    result.methods.should be_empty
    result.cutoffs.first.message.should match(/blocks/)
  end

  it "reads `self` as the enclosing class" do
    method = single_method("class Box\n  def itself : Box\n    self\n  end\nend")
    method.body.as(Tartan::IR::Var).name.should eq("self")
    method.return_type.should eq(Tartan::IR::Type::Nominal.new("Box"))
  end

  it "turns case/when into branches keyed on the subject" do
    source = "def caser(x : Int32) : String\n  case x\n  when 1\n    \"one\"\n  else\n    \"other\"\n  end\nend"
    branch = single_method(source).body.as(Tartan::IR::Branch)
    branch.subject.as(Tartan::IR::Var).name.should eq("x")
    branch.then_branch.as(Tartan::IR::Literal).value.should eq("one")
    branch.else_branch.as(Tartan::IR::Literal).value.should eq("other")
  end

  it "translates while and until into loops" do
    while_method = single_method("def count(n : Int32) : Int32\n  i = 0\n  while i < n\n    i = i + 1\n  end\n  i\nend")
    while_loop = while_method.body.as(Tartan::IR::Seq).exprs.find(&.is_a?(Tartan::IR::Loop)).as(Tartan::IR::Loop)
    while_loop.condition.as(Tartan::IR::Call).callee.should eq("Int32#<")
    until_method = single_method("def tick(n : Int32) : Int32\n  i = 0\n  until i >= n\n    i = i + 1\n  end\n  i\nend")
    until_loop = until_method.body.as(Tartan::IR::Seq).exprs.find(&.is_a?(Tartan::IR::Loop)).as(Tartan::IR::Loop)
    until_loop.condition.as(Tartan::IR::Branch).predicate.should eq(Tartan::IR::Predicate::Truthy)
  end

  it "records a raise path as an assumption" do
    method = single_method("def pick(x : Int32) : Int32\n  return 0 if x > 0\n  raise \"boom\"\nend")
    method.assumptions.map(&.source).should contain("raise_path")
  end

  it "does not record a raise path when the body returns on every path" do
    method = single_method("def pick(x : Int32) : Int32\n  x\nend")
    method.assumptions.map(&.source).should_not contain("raise_path")
  end

  it "does not record a raise path when a rescue catches the raise" do
    method = single_method("def safe(x : Int32) : Int32\n  begin\n    raise \"boom\" if x < 0\n    x\n  rescue\n    0\n  end\nend")
    method.assumptions.map(&.source).should_not contain("raise_path")
  end

  it "records a raise path when a rescue names a different class" do
    source = "def unsafe(x : Int32) : Int32\n  begin\n    raise ArgumentError.new(\"boom\") if x < 0\n    x\n  rescue TypeError\n    0\n  end\nend"
    method = single_method(source)
    method.assumptions.map(&.source).should contain("raise_path")
  end

  it "catches a raised subclass when the rescue names Exception" do
    source = "def safe(x : Int32) : Int32\n  begin\n    raise ArgumentError.new(\"boom\") if x < 0\n    x\n  rescue Exception\n    0\n  end\nend"
    method = single_method(source)
    method.assumptions.map(&.source).should_not contain("raise_path")
  end

  it "records a raise path when an earlier chained rescue handler raises" do
    source = "def unsafe(x : Int32) : Int32\n  begin\n    x\n  rescue ArgumentError\n    raise \"second\"\n  rescue\n    0\n  end\nend"
    method = single_method(source)
    method.assumptions.map(&.source).should contain("raise_path")
  end

  it "records a raise path when the rescue handler itself raises" do
    method = single_method("def safe(x : Int32) : Int32\n  begin\n    x\n  rescue\n    raise \"boom\"\n  end\nend")
    method.assumptions.map(&.source).should contain("raise_path")
  end

  it "catches a raise when a rescue clause names several classes" do
    source = "def safe(x : Int32) : Int32\n  begin\n    raise TypeError.new(\"boom\") if x < 0\n    x\n  rescue error : ArgumentError | TypeError\n    0\n  end\nend"
    method = single_method(source)
    method.assumptions.map(&.source).should_not contain("raise_path")
  end

  it "resolves an exception superclass from a relative required file" do
    dir = File.join(Dir.tempdir, "tartan-crystal-require-#{Process.pid}-#{Random.rand(1_000_000)}")
    FileUtils.mkdir_p(dir)
    begin
      File.write(File.join(dir, "errors.cr"), "class CustomError < ArgumentError\nend\n")
      main = File.join(dir, "main.cr")
      File.write(main, <<-CR)
        require "./errors"

        def safe(x : Int32) : Int32
          begin
            raise CustomError.new("boom") if x < 0
            x
          rescue ArgumentError
            0
          end
        end
        CR
      result = Tartan::Frontends::Crystal::Frontend.translate_file(main)
      result.methods.first.assumptions.map(&.source).should_not contain("raise_path")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "follows require cycles when resolving exception superclasses" do
    dir = File.join(Dir.tempdir, "tartan-crystal-cycle-#{Process.pid}-#{Random.rand(1_000_000)}")
    FileUtils.mkdir_p(dir)
    begin
      File.write(File.join(dir, "left.cr"), "require \"./right\"\nclass LeftError < RightError\nend\n")
      File.write(File.join(dir, "right.cr"), "require \"./left\"\nclass RightError < ArgumentError\nend\n")
      main = File.join(dir, "main.cr")
      File.write(main, <<-CR)
        require "./left"

        def safe(x : Int32) : Int32
          begin
            raise LeftError.new("boom") if x < 0
            x
          rescue ArgumentError
            0
          end
        end
        CR
      result = Tartan::Frontends::Crystal::Frontend.translate_file(main)
      result.methods.first.assumptions.map(&.source).should_not contain("raise_path")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "translates begin/rescue into a rescue node" do
    source = "def safe(x : Int32) : Int32\n  begin\n    raise \"boom\" if x < 0\n    x\n  rescue\n    0\n  end\nend"
    method = single_method(source)
    method.body.as(Tartan::IR::Rescue).rescue_body.as(Tartan::IR::Literal).value.should eq(0)
    method.return_type.should eq(int_type)
  end

  it "keeps the first rescue variable and every rescue arm's type" do
    source = <<-CR
      def safe(x : Int32) : Int32
        begin
          x
        rescue error : ArgumentError
          1
        rescue
          2
        end
      end
      CR
    rescue_expr = single_method(source).body.as(Tartan::IR::Rescue)
    rescue_expr.rescue_var.should eq("error")
    rescue_expr.rescue_body.as(Tartan::IR::Rescue).rescue_body.as(Tartan::IR::Literal).value.should eq(2)
    rescue_expr.static_type.normalize.should eq(int_type)
  end

  it "turns constructs outside the supported subset into per-method cutoffs" do
    sources = {
      "def f(xs : Array(Int32)) : Int32\n  xs.each { |x| x }\nend" => /blocks/,
      "def f : Int32\n  { a: 1 }\nend"                             => /NamedTupleLiteral/,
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

  it "keeps the nil path of a bare return in the inferred return type" do
    method = single_method("def early(x : Int32)\n  return if x\n  1\nend")
    method.return_type.should eq(Tartan::IR::Type::Union.new([int_type, Tartan::IR::Type::NilTy.new]))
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

  it "cuts off a macro with its reason rather than widening it" do
    result = translate_source("def generated : Int32\n  {{ 1 + 2 }}\nend")
    result.methods.should be_empty
    result.cutoffs.first.reason.should eq(Tartan::IR::CutoffReason::Metaprogramming)
    result.cutoffs.first.message.should match(/Crystal::MacroExpression/)
  end

  it "reads and writes an instance variable inside one method" do
    body = single_method("def store : Int32\n  @count = 5\n  @count\nend").body.as(Tartan::IR::Seq)
    write = body.exprs.first.as(Tartan::IR::IvarWrite)
    write.name.should eq("@count")
    write.value.as(Tartan::IR::Literal).value.should eq(5)
    read = body.exprs.last.as(Tartan::IR::IvarRead)
    read.name.should eq("@count")
    read.static_type.should eq(int_type)
  end

  it "types a declared constant by its assignment and records the premise" do
    result = translate_source("MAX = 10\n\ndef cap : Int32\n  MAX\nend")
    method = result.methods.first
    method.body.as(Tartan::IR::ConstantRead).name.should eq("MAX")
    method.hypotheses.size.should eq(1)
    method.hypotheses.first.symbol.should eq("MAX")
    method.hypotheses.first.lean_prop.should contain("Tartan.ConstantValue")
  end

  it "treats a constant path the file cannot type as the class it names" do
    var = single_method("def limit : Other::LIMIT\n  Other::LIMIT\nend").body.as(Tartan::IR::Var)
    var.name.should eq("Other::LIMIT")
    var.static_type.should eq(Tartan::IR::Type::Nominal.new("Other::LIMIT"))
  end

  it "builds array, tuple and range literals as constructor calls" do
    list = single_method("def list : Array(Int32)\n  [1, 2]\nend").body.as(Tartan::IR::Call)
    list.callee.should eq("Array")
    list.return_type.should eq(Tartan::IR::Type::Nominal.new("Array", [int_type]))

    # A tuple keeps every element type in order: `{1, "s"}` is not an `Array` of the union.
    pair = single_method("def pair : Tuple(Int32, String)\n  {1, \"s\"}\nend").body.as(Tartan::IR::Call)
    pair.callee.should eq("Tuple")
    pair.args.size.should eq(2)
    pair.return_type.should eq(Tartan::IR::Type::Tuple.new([int_type, string_type]))

    span = single_method("def span : Range(Int32, Int32)\n  1..3\nend").body.as(Tartan::IR::Call)
    span.callee.should eq("Range")
    span.return_type.should eq(Tartan::IR::Type::Nominal.new("Range", [int_type]))
  end

  it "stands a char and a regex for their own classes" do
    letter = single_method("def letter : Char\n  'a'\nend").body.as(Tartan::IR::Call)
    letter.callee.should eq("Char")
    letter.return_type.should eq(Tartan::IR::Type::Nominal.new("Char"))

    pattern = single_method("def pattern : Regex\n  /ab/\nend").body.as(Tartan::IR::Call)
    pattern.callee.should eq("Regex")
    pattern.return_type.should eq(Tartan::IR::Type::Nominal.new("Regex"))
  end

  it "interpolates into a string constructor call" do
    call = single_method("def shout(x : Int32) : String\n  \"n=\#{x}\"\nend").body.as(Tartan::IR::Call)
    call.callee.should eq("String")
    call.return_type.should eq(string_type)
    call.args.size.should eq(2)
    call.args.first.as(Tartan::IR::Literal).value.should eq("n=")
    call.args.last.as(Tartan::IR::Var).static_type.should eq(int_type)
  end

  it "splits a multiple assignment over a list literal" do
    body = single_method("def split : Int32\n  p, q = [1, 2]\n  p\nend").body.as(Tartan::IR::Seq)
    assigns = body.exprs.first.as(Tartan::IR::Seq).exprs.map(&.as(Tartan::IR::Assign))
    assigns.map(&.name).should eq(["p", "q"])
    assigns.last.value.as(Tartan::IR::Call).callee.should eq("Array")
  end

  it "applies an operator assignment to a local" do
    body = single_method("def tally : Int32\n  x = 1\n  x += 2\n  x\nend").body.as(Tartan::IR::Seq)
    added = body.exprs[1].as(Tartan::IR::Assign).value.as(Tartan::IR::Call)
    added.callee.should eq("Int32#+")
    body.static_type.should eq(int_type)
  end

  it "cuts off a method that touches a class variable" do
    result = translate_source("class Settings\n  def touch : Int32\n    @@count = 0\n    @@count += 1\n  end\nend")
    result.methods.should be_empty
    result.cutoffs.size.should eq(1)
    result.cutoffs.first.reason.should eq(Tartan::IR::CutoffReason::UnsupportedSyntax)
    result.cutoffs.first.message.should match(/class variables/)
  end

  it "keeps a defaulted parameter optional without evaluating its value" do
    method = single_method("def scaled(value : Int32, factor : Int32 = 2) : Int32\n  value + factor\nend")
    method.params.map(&.name).should eq(["value", "factor"])
    method.params.last.type.should eq(int_type)
    method.return_type.should eq(int_type)
  end

  it "types a defaulted parameter without a restriction as top" do
    method = single_method("def echo(value = 5)\n  value\nend")
    method.params.first.type.should eq(top_type)
  end

  it "declares a local with an explicit type" do
    body = single_method("def score : Int32\n  total : Int32 = 5\n  total\nend").body.as(Tartan::IR::Seq)
    body.exprs.first.as(Tartan::IR::Assign).name.should eq("total")
    body.exprs.last.as(Tartan::IR::Var).static_type.should eq(int_type)
  end

  it "declares a local without a value" do
    body = single_method("def later : Int32\n  total : Int32\n  total = 5\n  total\nend").body.as(Tartan::IR::Seq)
    body.exprs[1].as(Tartan::IR::Assign).name.should eq("total")
    body.exprs.last.as(Tartan::IR::Var).static_type.should eq(int_type)
  end

  it "cuts off a declaration that disagrees with the bound local" do
    result = translate_source("def clash : Int32\n  x : Int32 = 5\n  x : String = \"s\"\n  1\nend")
    result.methods.should be_empty
    result.cutoffs.first.message.should match(/type declaration for x says/)
  end

  it "builds a generic constructor with its type arguments" do
    call = single_method("def empty_list : Array(Int32)\n  Array(Int32).new\nend").body.as(Tartan::IR::Call)
    call.callee.should eq("Array")
    call.return_type.should eq(Tartan::IR::Type::Nominal.new("Array", [int_type] of Tartan::IR::Type))

    table = single_method("def empty_table : Hash(String, Int32)\n  Hash(String, Int32).new\nend").body.as(Tartan::IR::Call)
    table.callee.should eq("Hash")
    table.return_type.should eq(Tartan::IR::Type::Nominal.new("Hash", [string_type, int_type] of Tartan::IR::Type))
  end

  it "keeps a tuple literal positional and gives a range its endpoint type" do
    pair = single_method("def pair : Tuple(Int32, String)\n  {1, \"s\"}\nend").body.as(Tartan::IR::Call)
    pair.return_type.should eq(Tartan::IR::Type::Tuple.new([int_type, string_type] of Tartan::IR::Type))

    span = single_method("def span : Range(Int32, Int32)\n  1..3\nend").body.as(Tartan::IR::Call)
    span.return_type.should eq(Tartan::IR::Type::Nominal.new("Range", [int_type] of Tartan::IR::Type))
  end

  it "ignores include and extend" do
    result = translate_source("module Helper\nend\n\nclass Uses\n  include Helper\n\n  def value : Int32\n    1\n  end\nend")
    result.file_cutoffs.should be_empty
    result.methods.size.should eq(1)
  end

  it "expands a type alias to the type it names" do
    result = translate_source("alias Count = Int32\n\ndef take(value : Count) : Count\n  value\nend")
    result.file_cutoffs.should be_empty
    result.methods.first.return_type.should eq(int_type)
    result.methods.first.params.first.type.should eq(int_type)
  end

  it "expands an alias chain and an alias to a generic type" do
    source = <<-CR
      alias Count = Int32
      alias MaybeCount = Count | Nil
      alias Pair = Tuple(String, Count)

      def take(value : MaybeCount, pair : Pair, list : Array(Count)) : MaybeCount
        value
      end
      CR
    result = translate_source(source)
    result.file_cutoffs.should be_empty
    method = result.methods.first
    expected = Tartan::IR::Type::Union.new([int_type, Tartan::IR::Type::NilTy.new]).normalize
    method.params[0].type.normalize.should eq(expected)
    method.params[1].type.should eq(Tartan::IR::Type::Nominal.new("Tuple", [string_type, int_type] of Tartan::IR::Type))
    method.params[2].type.should eq(Tartan::IR::Type::Nominal.new("Array", [int_type] of Tartan::IR::Type))
  end

  it "follows a relative require to find an alias declared in another file" do
    dir = File.join(Dir.tempdir, "tartan-crystal-alias-#{Process.pid}-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(dir)
    begin
      File.write(File.join(dir, "requirement.cr"), "alias Requirement = Version | Ref | Any\n")
      main = File.join(dir, "dependency.cr")
      File.write(main, "require \"./requirement\"\n\ndef take(value : Requirement) : Requirement\n  value\nend\n")
      result = Tartan::Frontends::Crystal::Frontend.translate_file(main)
      result.file_cutoffs.should be_empty
      method = result.methods.first
      expected = Tartan::IR::Type::Union.new([
        Tartan::IR::Type::Nominal.new("Version"),
        Tartan::IR::Type::Nominal.new("Ref"),
        Tartan::IR::Type::Nominal.new("Any"),
      ]).normalize
      method.return_type.normalize.should eq(expected)
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "expands same-named aliases in different namespaces to their own types" do
    source = <<-CR
      module Left
        alias Item = Int32
      end
      module Right
        alias Item = String
      end

      def take(left : Left::Item, right : Right::Item) : Int32
        1
      end
      CR
    result = translate_source(source)
    result.file_cutoffs.should be_empty
    method = result.methods.first
    method.params[0].type.should eq(int_type)
    method.params[1].type.should eq(string_type)
  end

  it "resolves aliases from the innermost enclosing namespace outward" do
    source = <<-CR
      alias Fallback = Int32

      module Outer
        alias Item = Int32
        module Inner
          alias Item = String

          def take(inner : Item, outer : Outer::Item, fallback : Fallback) : Item
            inner
          end
        end
      end
      CR
    result = translate_source(source)
    result.file_cutoffs.should be_empty
    method = result.methods.first
    method.params[0].type.should eq(string_type)
    method.params[1].type.should eq(int_type)
    method.params[2].type.should eq(int_type)
    method.return_type.should eq(string_type)
  end

  it "does not resolve an unqualified name past a nearer class declaration" do
    source = <<-CR
      alias Item = Int32

      module Outer
        class Item
        end

        def take(value : Item) : Int32
          1
        end
      end
      CR
    result = translate_source(source)
    result.file_cutoffs.should be_empty
    result.methods.first.params.first.type.should eq(Tartan::IR::Type::Nominal.new("Item"))
  end

  it "follows a non-relative require from the source directory and project roots" do
    dir = File.join(Dir.tempdir, "tartan-crystal-root-#{Process.pid}-#{Random.rand(1_000_000)}")
    FileUtils.mkdir_p(File.join(dir, "src"))
    FileUtils.mkdir_p(File.join(dir, "lib", "support"))
    begin
      File.write(File.join(dir, "src", "local.cr"), "alias Local = Int32\n")
      File.write(File.join(dir, "lib", "support", "remote.cr"), "alias Remote = String\n")
      main = File.join(dir, "src", "main.cr")
      File.write(main, <<-CR)
        require "local"
        require "support/remote"

        def take(local : Local, remote : Remote) : Int32
          1
        end
        CR
      result = Tartan::Frontends::Crystal::Frontend.translate_file(main)
      result.file_cutoffs.should be_empty
      method = result.methods.first
      method.params[0].type.should eq(int_type)
      method.params[1].type.should eq(string_type)
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "follows an absolute require path" do
    dir = File.join(Dir.tempdir, "tartan-crystal-abs-#{Process.pid}-#{Random.rand(1_000_000)}")
    FileUtils.mkdir_p(File.join(dir, "shared"))
    begin
      required = File.join(dir, "shared", "requirement.cr")
      File.write(required, "alias Absolute = String\n")
      main = File.join(dir, "main.cr")
      File.write(main, "require #{required.inspect}\n\ndef take(value : Absolute) : String\n  value\nend\n")
      result = Tartan::Frontends::Crystal::Frontend.translate_file(main)
      result.file_cutoffs.should be_empty
      method = result.methods.first
      method.params.first.type.should eq(string_type)
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "cuts off a recursive type alias instead of recursing" do
    result = translate_source("alias Loop = Loop | Nil\n\ndef take(value : Loop) : Int32\n  1\nend")
    result.cutoffs.should_not be_empty
    result.cutoffs.first.message.should contain("recursive type alias: Loop")
  end

  it "cuts off an enum with its member names" do
    result = translate_source("enum Color\n  Red\n  Green\nend")
    result.file_cutoffs.first.reason.should eq(Tartan::IR::CutoffReason::Metaprogramming)
    result.file_cutoffs.first.message.should match(/Color \(Red, Green\)/)
  end
end
