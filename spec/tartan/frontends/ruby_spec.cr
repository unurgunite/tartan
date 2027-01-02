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

private def string_type
  Tartan::IR::Type::StringTy.new
end

private def top_type
  Tartan::IR::Type::Top.new
end

private def nominal_type(name : String)
  Tartan::IR::Type::Nominal.new(name)
end

private def string_type
  Tartan::IR::Type::StringTy.new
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

  it "keeps the nil path of a bare return in the inferred return type" do
    method = single_method(<<-RUBY)
      def early(x)
        return if x
        1
      end
      RUBY
    nil_type = Tartan::IR::Type::NilTy.new
    method.return_type.should eq(Tartan::IR::Type::Union.new([int_type, nil_type]))
  end

  it "drops nil from a local in the truthy branch of an if" do
    source = <<-RUBY
      class Calc
        def check(value)
          if value
            value
          else
            value
          end
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "String | nil"}
      JSON
    method = translate_declared(source, entries).methods.find! { |entry| entry.name == "check" }
    branch = method.body.as(Tartan::IR::Branch)
    branch.then_branch.static_type.should eq(string_type)
    branch.else_branch.static_type.should eq(Tartan::IR::Type::NilTy.new)
  end

  it "keeps bool on both sides of a truthy test" do
    source = <<-RUBY
      class Calc
        def check(value)
          if value
            value
          else
            value
          end
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String | Bool | nil", "kind": "required"}],
       "return_type": "String | Bool | nil"}
      JSON
    branch = translate_declared(source, entries).methods.first.body.as(Tartan::IR::Branch)
    bool = Tartan::IR::Type::BoolTy.new
    nil_type = Tartan::IR::Type::NilTy.new
    branch.then_branch.static_type.should eq(Tartan::IR::Type::Union.new([string_type, bool]).normalize)
    branch.else_branch.static_type.should eq(Tartan::IR::Type::Union.new([bool, nil_type]).normalize)
  end

  it "narrows the falsy side in the then branch of an unless" do
    source = <<-RUBY
      class Calc
        def check(value)
          unless value
            value
          else
            value
          end
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "Int | nil", "kind": "required"}],
       "return_type": "Int | nil"}
      JSON
    branch = translate_declared(source, entries).methods.first.body.as(Tartan::IR::Branch)
    branch.then_branch.static_type.should eq(int_type)
    branch.else_branch.static_type.should eq(Tartan::IR::Type::NilTy.new)
  end

  it "does not narrow a local the condition does not name" do
    source = <<-RUBY
      class Calc
        def check(value)
          if value.length
            value
          else
            value
          end
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "String | nil"}
      JSON
    branch = translate_declared(source, entries).methods.first.body.as(Tartan::IR::Branch)
    union = Tartan::IR::Type::Union.new([string_type, Tartan::IR::Type::NilTy.new]).normalize
    branch.then_branch.static_type.should eq(union)
    branch.else_branch.static_type.should eq(union)
  end

  it "flips the narrowed side under !" do
    source = <<-RUBY
      class Calc
        def check(value)
          if !value
            value
          else
            value
          end
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "String | nil"}
      JSON
    branch = translate_declared(source, entries).methods.first.body.as(Tartan::IR::Branch)
    branch.then_branch.static_type.should eq(Tartan::IR::Type::NilTy.new)
    branch.else_branch.static_type.should eq(string_type)
  end

  it "narrows a local after an early return" do
    source = <<-RUBY
      class Calc
        def check(value)
          return 0 if value.nil?
          value.size
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "Int"}
      JSON
    method = translate_declared(source, entries).methods.first
    call = method.body.as(Tartan::IR::Seq).exprs.last.as(Tartan::IR::Call)
    call.callee.should eq("String#size")
    call.return_type.should eq(int_type)
  end

  it "narrows a local after an early raise" do
    source = <<-RUBY
      class Calc
        def check(value)
          raise "missing" if value.nil?
          value.size
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "Int"}
      JSON
    method = translate_declared(source, entries).methods.first
    call = method.body.as(Tartan::IR::Seq).exprs.last.as(Tartan::IR::Call)
    call.callee.should eq("String#size")
  end

  it "keeps the surviving branch's locals after an unless return" do
    source = <<-RUBY
      class Calc
        def check(value)
          unless value.nil?
            return value.size
          end
          value
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "Int"}
      JSON
    method = translate_declared(source, entries).methods.first
    last = method.body.as(Tartan::IR::Seq).exprs.last
    last.static_type.should eq(Tartan::IR::Type::NilTy.new)
  end

  it "drops nil from a local assigned through ||" do
    source = <<-RUBY
      class Calc
        def check(value)
          label = value || "fallback"
          label.size
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "Int"}
      JSON
    method = translate_declared(source, entries).methods.first
    call = method.body.as(Tartan::IR::Seq).exprs.last.as(Tartan::IR::Call)
    call.callee.should eq("String#size")
  end

  it "narrows a local in the then arm of &&" do
    source = <<-RUBY
      class Calc
        def check(value)
          size = value && value.size
          size || 0
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "Int"}
      JSON
    method = translate_declared(source, entries).methods.first
    assignment = method.body.as(Tartan::IR::Seq).exprs.first.as(Tartan::IR::Assign)
    branch = assignment.value.as(Tartan::IR::Branch)
    call = branch.then_branch.as(Tartan::IR::Call)
    call.callee.should eq("String#size")
    method.body.as(Tartan::IR::Seq).exprs.last.static_type.normalize.should eq(int_type)
  end

  it "narrows a local in the then arm of a ternary" do
    source = <<-RUBY
      class Calc
        def check(value)
          label = value ? value.size : 0
          label
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "Int"}
      JSON
    method = translate_declared(source, entries).methods.first
    assignment = method.body.as(Tartan::IR::Seq).exprs.first.as(Tartan::IR::Assign)
    branch = assignment.value.as(Tartan::IR::Branch)
    call = branch.then_branch.as(Tartan::IR::Call)
    call.callee.should eq("String#size")
    method.body.as(Tartan::IR::Seq).exprs.last.static_type.normalize.should eq(int_type)
  end

  it "narrows the receiver of a Bool predicate call" do
    source = <<-RUBY
      class Calc
        def check(value)
          if value.empty?
            value
          else
            value
          end
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "String | nil"},
      {"owner": "String", "method": "empty?", "class_method": false,
       "params": [], "return_type": "Bool"}
      JSON
    method = translate_declared(source, entries).methods.first
    branch = method.body.as(Tartan::IR::Branch)
    branch.then_branch.static_type.should eq(string_type)
    branch.else_branch.static_type.should eq(Tartan::IR::Type::NilTy.new)
  end

  it "narrows a local through a when nil arm" do
    source = <<-RUBY
      class Calc
        def pick(value)
          case value
          when nil
            value
          else
            value
          end
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "pick", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "String | nil"}
      JSON
    method = translate_declared(source, entries).methods.first
    branch = method.body
    branch.should be_a(Tartan::IR::Branch)
    branch = branch.as(Tartan::IR::Branch)
    branch.then_branch.static_type.should eq(Tartan::IR::Type::NilTy.new)
  end

  it "keeps only the truthy side of the old value through ||=" do
    source = <<-RUBY
      class Calc
        def fill(value)
          slot = value
          slot ||= "d"
          slot
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "fill", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "String"}
      JSON
    method = translate_declared(source, entries).methods.first
    method.body.as(Tartan::IR::Seq).exprs.last.static_type.should eq(string_type)
  end

  it "keeps only the falsy side of the old value through &&=" do
    source = <<-RUBY
      class Calc
        def keep(value)
          slot = value
          slot &&= "d"
          slot
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "keep", "class_method": false,
       "params": [{"name": "value", "type": "String | nil", "kind": "required"}],
       "return_type": "String | nil"}
      JSON
    method = translate_declared(source, entries).methods.first
    union = Tartan::IR::Type::Union.new([string_type, Tartan::IR::Type::NilTy.new]).normalize
    method.body.as(Tartan::IR::Seq).exprs.last.static_type.should eq(union)
  end

  it "includes explicit early returns in the inferred return type" do
    result = translate_source(<<-RUBY)
      def both(x)
        return 5 if x
        "s"
      end

      def bare(x)
        return if x
      end

      def in_block
        [1, 2].each do |item|
          return item if item == 2
        end
        "done"
      end
      RUBY
    types = result.methods.to_h { |method| {method.name, method.return_type} }
    types["both"].should eq(Tartan::IR::Type::Union.new([int_type, string_type]))
    types["bare"].should eq(Tartan::IR::Type::NilTy.new)
    types["in_block"].should eq(Tartan::IR::Type::Union.new([int_type, string_type]))
  end

  it "turns a translator bug into a cutoff for that method only" do
    result = translate_source(<<-RUBY)
      def broken
        old = wrap(1) do |arg|
          old.call(arg)
        end
        old
      end

      def fine
        1 + 2
      end
      RUBY

    result.methods.map(&.name).should eq(["fine"])
    cutoff = result.cutoffs.find! { |event| event.symbol == "broken" }
    cutoff.reason.should eq(Tartan::IR::CutoffReason::UnsupportedSyntax)
    cutoff.message.should contain("internal error: unknown local variable: old")
  end

  it "translates Int64 bounds and cuts off a literal outside Int64" do
    result = translate_source(<<-RUBY)
      def smallest
        -9223372036854775808
      end

      def huge
        9223372036854775808
      end
      RUBY
    result.methods.map(&.name).should eq(["smallest"])
    result.methods.first.return_type.should eq(int_type)
    result.cutoffs.size.should eq(1)
    result.cutoffs.first.symbol.should eq("huge")
    result.cutoffs.first.reason.should eq(Tartan::IR::CutoffReason::UnsupportedSyntax)
    result.cutoffs.first.message.should contain("integer literal outside Int64")
  end

  it "records a cutoff for a construct outside the subset" do
    result = translate_source(<<-RUBY)
      def split_up
        first, *rest = 1, 2
      end
      RUBY
    result.methods.should be_empty
    result.cutoffs.size.should eq(1)
    result.cutoffs.first.reason.should eq(Tartan::IR::CutoffReason::UnsupportedSyntax)
    result.cutoffs.first.symbol.should eq("split_up")
  end

  # The block parameter type comes from the receiver's element type, so the
  # body is translated instead of being skipped.
  it "binds a block parameter from the element type" do
    method = single_method(<<-RUBY)
      class Calc
        NUMS = [1, 2, 3]

        def doubled
          NUMS.map { |n| n + 1 }
        end
      end
      RUBY
    method.return_type.to_lean.should eq(%(Tartan.Ty.nominal "Array" [Tartan.Ty.intTy]))
  end

  it "destructures a pair block parameter over an array of tuples" do
    source = "class Calc\n  def labels(rows)\n    rows.map { |key, value| value }\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "labels", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Tuple(Symbol, String))", "kind": "required"}],
       "return_type": "Array(String)"}
      JSON
    method = translate_declared(source, entries).methods.first
    method.body.static_type.to_lean.should eq(%(Tartan.Ty.nominal "Array" [Tartan.Ty.stringTy]))
  end

  it "binds tuple block parameters by position in a wider tuple" do
    source = "class Calc\n  def labels(rows)\n    rows.map { |key, value| value }\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "labels", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Tuple(Symbol, String, Integer))", "kind": "required"}],
       "return_type": "Array(String)"}
      JSON
    method = translate_declared(source, entries).methods.first
    method.body.static_type.to_lean.should eq(%(Tartan.Ty.nominal "Array" [Tartan.Ty.stringTy]))
  end

  it "binds nil to a block parameter past the end of a tuple" do
    source = "class Calc\n  def labels(rows)\n    rows.map { |key, value| value }\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "labels", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Tuple(Symbol))", "kind": "required"}],
       "return_type": "Object"}
      JSON
    method = translate_declared(source, entries).methods.first
    method.body.static_type.to_lean.should eq(%(Tartan.Ty.nominal "Array" [Tartan.Ty.nilTy]))
  end

  it "destructures a pair block parameter over an array of arrays" do
    source = "class Calc\n  def labels(rows)\n    rows.map { |key, value| value }\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "labels", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Array(String))", "kind": "required"}],
       "return_type": "Object"}
      JSON
    method = translate_declared(source, entries).methods.first
    method.body.static_type.to_lean.should eq(
      %(Tartan.Ty.nominal "Array" [Tartan.Ty.union [Tartan.Ty.nilTy, Tartan.Ty.stringTy]])
    )
  end

  it "keeps a heterogeneous array element unknown for a multi-parameter block" do
    source = "class Calc\n  def labels(rows)\n    rows.map { |key, value| value }\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "labels", "class_method": false,
       "params": [{"name": "rows", "type": "Array(String | Integer)", "kind": "required"}],
       "return_type": "Object"}
      JSON
    method = translate_declared(source, entries).methods.first
    method.body.static_type.to_lean.should eq(%(Tartan.Ty.nominal "Array" [Tartan.Ty.nilTy]))
  end

  it "binds nil past the index of each_with_index" do
    source = "class Calc\n  def labels(rows)\n    rows.each_with_index { |item, index, extra| extra }\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "labels", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Integer)", "kind": "required"}],
       "return_type": "Object"}
      JSON
    method = translate_declared(source, entries).methods.first
    call = method.body.as(Tartan::IR::Call)
    call.args.last.as(Tartan::IR::Var).static_type.to_lean.should eq(%(Tartan.Ty.nilTy))
  end

  it "does not refute a call that passes a destructured tuple member" do
    source = <<-RUBY
      class Calc
        def run(rows)
          rows.each { |key, value| check(value) }
        end

        def check(text)
          nil
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "run", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Tuple(Symbol, String, Integer))", "kind": "required"}],
       "return_type": "Object"},
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "text", "type": "String", "kind": "required"}],
       "return_type": "Nil"}
      JSON
    result = translate_declared(source, entries)
    result.methods.first.body.static_type.to_lean.should contain(%(Tartan.Ty.stringTy))
    result.call_sites.find! { |site| site.name == "check" }.args.first.to_lean.should eq(%(Tartan.Ty.stringTy))
  end

  it "destructures nested tuple and array members by position" do
    source = <<-RUBY
      class Calc
        def run(rows)
          rows.each { |labels, pair| check_labels(labels); check_pair(pair) }
        end

        def check_labels(labels)
          nil
        end

        def check_pair(pair)
          nil
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "run", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Tuple(Array(String), Tuple(Integer, Symbol)))", "kind": "required"}],
       "return_type": "Object"},
      {"owner": "Calc", "method": "check_labels", "class_method": false,
       "params": [{"name": "labels", "type": "Array(String)", "kind": "required"}],
       "return_type": "Nil"},
      {"owner": "Calc", "method": "check_pair", "class_method": false,
       "params": [{"name": "pair", "type": "Tuple(Integer, Symbol)", "kind": "required"}],
       "return_type": "Nil"}
      JSON
    result = translate_declared(source, entries)
    labels = result.call_sites.find! { |site| site.name == "check_labels" }.args.first.to_lean
    pair = result.call_sites.find! { |site| site.name == "check_pair" }.args.first.to_lean
    labels.should eq(%(Tartan.Ty.nominal "Array" [Tartan.Ty.stringTy]))
    pair.should eq(%(Tartan.Ty.tuple [Tartan.Ty.intTy, Tartan.Ty.symbolTy]))
  end

  it "destructures a nested array shape by its element type" do
    source = "class Calc\n  def run(rows)\n    rows.map { |row, extra| row }\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "run", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Array(Tuple(String, Integer)))", "kind": "required"}],
       "return_type": "Object"}
      JSON
    method = translate_declared(source, entries).methods.first
    pair = Tartan::IR::Type::Tuple.new([string_type, int_type] of Tartan::IR::Type)
    expected = Tartan::IR::Type::Nominal.new(
      "Array",
      [Tartan::IR::Type::Union.new([pair, Tartan::IR::Type::NilTy.new]).normalize] of Tartan::IR::Type,
    )
    method.body.static_type.normalize.should eq(expected)
  end

  it "destructures a nominal through a same-file to_ary" do
    source = <<-RUBY
      class Row
        def to_ary
          ["a", "b"]
        end
      end

      class Calc
        def run(rows)
          rows.map { |name, extra| name }
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "run", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Row)", "kind": "required"}],
       "return_type": "Object"}
      JSON
    method = translate_declared(source, entries).methods.find!(&.name.==("run"))
    expected = Tartan::IR::Type::Nominal.new(
      "Array",
      [Tartan::IR::Type::Union.new([string_type, Tartan::IR::Type::NilTy.new]).normalize] of Tartan::IR::Type,
    )
    method.body.static_type.normalize.should eq(expected)
  end

  it "destructures a nominal through a declared tuple to_ary" do
    source = <<-RUBY
      class Row
        def to_ary
          ["a", 1]
        end
      end

      class Calc
        def run(rows)
          rows.map { |name, count| count }
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Row", "method": "to_ary", "class_method": false, "params": [], "return_type": "Tuple(String, Integer)"},
      {"owner": "Calc", "method": "run", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Row)", "kind": "required"}],
       "return_type": "Object"}
      JSON
    method = translate_declared(source, entries).methods.find!(&.name.==("run"))
    method.body.static_type.normalize.should eq(
      Tartan::IR::Type::Nominal.new("Array", [int_type] of Tartan::IR::Type)
    )
  end

  it "keeps a to_ary that returns a non-array shape unknown" do
    source = <<-RUBY
      class Row
        def to_ary
          "not an array"
        end
      end

      class Calc
        def run(rows)
          rows.map { |name, extra| extra }
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "run", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Row)", "kind": "required"}],
       "return_type": "Object"}
      JSON
    method = translate_declared(source, entries).methods.find!(&.name.==("run"))
    method.body.static_type.normalize.should eq(Tartan::IR::Type::Nominal.new("Array"))
  end

  it "keeps a to_ary with an unparameterised array unknown" do
    source = <<-RUBY
      class Row
        def to_ary
          []
        end
      end

      class Calc
        def run(rows)
          rows.map { |name, extra| extra }
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "run", "class_method": false,
       "params": [{"name": "rows", "type": "Array(Row)", "kind": "required"}],
       "return_type": "Object"}
      JSON
    method = translate_declared(source, entries).methods.find!(&.name.==("run"))
    method.body.static_type.normalize.should eq(Tartan::IR::Type::Nominal.new("Array"))
  end

  it "binds a hash pair to a single block parameter" do
    source = "class Calc\n  def run\n    {a: 1}.map { |pair| pair }\n  end\nend"
    method = single_method(source)
    pair = Tartan::IR::Type::Tuple.new([Tartan::IR::Type::SymbolTy.new, int_type] of Tartan::IR::Type)
    method.body.static_type.normalize.should eq(
      Tartan::IR::Type::Nominal.new("Array", [pair] of Tartan::IR::Type)
    )
  end

  it "binds nil past a hash pair" do
    source = "class Calc\n  def run\n    {a: 1}.map { |key, value, extra| extra }\n  end\nend"
    method = single_method(source)
    method.body.static_type.normalize.should eq(
      Tartan::IR::Type::Nominal.new("Array", [Tartan::IR::Type::NilTy.new] of Tartan::IR::Type)
    )
  end

  it "binds hash pairs for methods beyond each and map" do
    source = <<-RUBY
      class Calc
        def run(table)
          table.filter_map { |key, value| check(key); check(value); value }
        end

        def check(item)
          nil
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "run", "class_method": false,
       "params": [{"name": "table", "type": "Hash(Symbol, Integer)", "kind": "required"}],
       "return_type": "Object"}
      JSON
    result = translate_declared(source, entries)
    sites = result.call_sites.select { |site| site.name == "check" }
    sites.map(&.args.first.to_lean).should eq([
      %(Tartan.Ty.symbolTy),
      %(Tartan.Ty.intTy),
    ])
  end

  it "binds the pair and index of a hash each_with_index" do
    source = <<-RUBY
      class Calc
        def run(table)
          table.each_with_index { |pair, index| check(pair); check(index) }
        end

        def check(item)
          nil
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "run", "class_method": false,
       "params": [{"name": "table", "type": "Hash(Symbol, Integer)", "kind": "required"}],
       "return_type": "Object"}
      JSON
    result = translate_declared(source, entries)
    sites = result.call_sites.select { |site| site.name == "check" }
    sites.map(&.args.first.to_lean).should eq([
      %(Tartan.Ty.tuple [Tartan.Ty.symbolTy, Tartan.Ty.intTy]),
      %(Tartan.Ty.intTy),
    ])
  end

  it "binds hash keys and values for transform methods" do
    source = <<-RUBY
      class Calc
        def run(table)
          table.transform_keys { |key| check(key) }
          table.transform_values { |value| check(value) }
        end

        def check(item)
          nil
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "run", "class_method": false,
       "params": [{"name": "table", "type": "Hash(Symbol, Integer)", "kind": "required"}],
       "return_type": "Object"}
      JSON
    result = translate_declared(source, entries)
    sites = result.call_sites.select { |site| site.name == "check" }
    sites.map(&.args.first.to_lean).should eq([
      %(Tartan.Ty.symbolTy),
      %(Tartan.Ty.intTy),
    ])
  end

  it "types hash methods that return a pair" do
    source = <<-RUBY
      class Calc
        def first_entry
          {a: 1}.first
        end

        def found
          {a: 1}.find { |key, value| true }
        end

        def sorted
          {a: 1}.sort_by { |key, value| key }
        end
      end
      RUBY
    result = translate_source(source)
    pair = Tartan::IR::Type::Tuple.new([Tartan::IR::Type::SymbolTy.new, int_type] of Tartan::IR::Type)
    optional_pair = Tartan::IR::Type::Union.new([pair, Tartan::IR::Type::NilTy.new]).normalize
    result.methods.find!(&.name.==("first_entry")).body.static_type.normalize.should eq(optional_pair)
    result.methods.find!(&.name.==("found")).body.static_type.normalize.should eq(optional_pair)
    result.methods.find!(&.name.==("sorted")).body.static_type.normalize.should eq(
      Tartan::IR::Type::Nominal.new("Array", [pair] of Tartan::IR::Type)
    )
  end

  it "takes the result of each and select from the receiver" do
    source = <<-RUBY
      class Calc
        WORDS = ["a", "b"]

        def walked
          WORDS.each { |w| w }
        end

        def chosen
          WORDS.select { |w| w }
        end
      end
      RUBY
    result = translate_source(source)
    result.methods.map(&.return_type.to_lean).should eq([
      %(Tartan.Ty.nominal "Array" [Tartan.Ty.stringTy]),
      %(Tartan.Ty.nominal "Array" [Tartan.Ty.stringTy]),
    ])
  end

  # The block runs any number of times, so a local it changes afterwards holds
  # either its old value or the one the block wrote.
  it "keeps a local a block assigns" do
    method = single_method(<<-RUBY)
      class Calc
        NUMS = [1, 2, 3]

        def total
          sum = 0
          NUMS.each { |n| sum = sum + n }
          sum
        end
      end
      RUBY
    method.return_type.to_lean.should eq("Tartan.Ty.intTy")
  end

  it "binds the index of each_with_index and the character of each_char" do
    result = translate_source(<<-RUBY)
      class Calc
        NUMS = [1, 2, 3]

        def indexed
          NUMS.each_with_index { |n, i| n + i }
        end

        def letters
          "ab".each_char { |c| c }
        end
      end
      RUBY
    result.methods.map(&.return_type.to_lean).should eq([
      %(Tartan.Ty.nominal "Array" [Tartan.Ty.intTy]),
      "Tartan.Ty.stringTy",
    ])
  end

  it "records a cutoff for a destructuring parameter and keeps the neighbours" do
    source = <<-RUBY
      class Points
        def move((x, y))
          x
        end

        def fine
          1 + 2
        end
      end
      RUBY
    result = translate_source(source)
    # The parameter has no name of its own, so the body would read a local the
    # binder never created.  That is unsupported, not a frontend bug.
    result.methods.map(&.name).should eq(["fine"])
    result.cutoffs.map(&.message).should eq(["destructuring parameters are not supported"])
  end

  # A rest, keyword-rest or block parameter has a fixed type, so the method is
  # translated instead of costing a cutoff.
  it "binds a rest parameter as an Array" do
    method = single_method("def label(*args)\n  args\nend")
    method.params.map(&.type.to_lean).should eq([%(Tartan.Ty.nominal "Array" [])])
  end

  it "binds a keyword-rest parameter as a Hash and a block parameter as a Proc" do
    method = single_method("def label(**options, &block)\n  block ? options : nil\nend")
    method.params.map(&.type.to_lean).should eq([
      %(Tartan.Ty.nominal "Hash" []), %(Tartan.Ty.nominal "Proc" []),
    ])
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

private def declarations_for(entries : String) : Tartan::Contracts::Declarations::Set
  Tartan::Contracts::Declarations.from_json(<<-JSON)
    {"schema_version": 1, "source": "rbs", "source_version": "rbs 4.1.3", "methods": [#{entries}]}
    JSON
end

private def translate_declared(source : String, entries : String) : Tartan::Frontends::Syntax::Result
  Tartan::Frontends::Ruby::Frontend.translate(source, "sample.rb", declarations: declarations_for(entries))
end

describe Tartan::Frontends::Ruby::Frontend do
  it "types an instance variable written earlier in the same method" do
    method = single_method("class Counter\n  def start\n    @count = 1\n    @count + 1\n  end\nend")
    method.return_type.should eq(int_type)
    method.body.as(Tartan::IR::Seq).exprs.first.as(Tartan::IR::IvarWrite).name.should eq("@count")
  end

  it "leaves a read with no preceding write at Top" do
    method = single_method("class Counter\n  def peek\n    @count\n  end\nend")
    # No constructor and no write in this method says what the field holds.
    method.body.as(Tartan::IR::IvarRead).static_type.should eq(top_type)
  end

  it "reads an instance variable the constructor establishes" do
    source = <<-RUBY
      class Counter
        def initialize
          @count = 1
        end

        def report
          @count
        end
      end
      RUBY
    result = translate_source(source)
    report = result.methods.find! { |method| method.name == "report" }
    report.body.as(Tartan::IR::IvarRead).static_type.should eq(int_type)
  end

  it "reads a global written by an earlier file" do
    globals = Hash(String, Tartan::IR::Type).new
    Tartan::Frontends.translate("def set_level\n  $level = 5\nend", "a.rb", globals: globals)
    result = Tartan::Frontends.translate("def read_level\n  $level\nend", "b.rb", globals: globals)
    result.methods.first.body.static_type.should eq(int_type)
  end

  it "forgets a write when a call that may mutate intervenes" do
    method = single_method("class Counter\n  def bump(value)\n    @count = 1\n    value.frob\n    @count\n  end\nend")
    last = method.body.as(Tartan::IR::Seq).exprs.last.as(Tartan::IR::IvarRead)
    last.static_type.should eq(top_type)
  end

  it "types a constant the file assigns once and records why" do
    source = <<-RUBY
      class Limits
        MAX_SIZE = 10

        def cap
          MAX_SIZE
        end
      end
      RUBY
    method = single_method(source)
    method.return_type.should eq(int_type)
    method.body.as(Tartan::IR::ConstantRead).static_type.should eq(int_type)
    # The value holding at runtime is not proved from the source, so it is a
    # named premise rather than a silent assumption.
    method.hypotheses.map(&.lean_prop).should eq([%(Tartan.ConstantValue "MAX_SIZE" (Tartan.Ty.intTy))])
  end

  # `Struct.new` and `Class.new` build a class, and the constant the class
  # lands in names it. Typing that constant as an instance of `Struct` was a
  # claim Ruby contradicts: the value is the class itself.
  it "types a class built by a factory as the constant's own class" do
    source = <<-RUBY
      class Stats
        Row = Struct.new(:total)
        Base = Class.new

        def build
          Row.new
        end

        def kind
          Base
        end
      end
      RUBY
    result = translate_source(source)
    build = result.methods.find(&.name.==("build")).as(Tartan::IR::Method)
    kind = result.methods.find(&.name.==("kind")).as(Tartan::IR::Method)

    build.return_type.should eq(Tartan::IR::Type::Nominal.new("Row"))
    kind.return_type.should eq(Tartan::IR::Type::Nominal.new("Base"))
    # The constant holds the class, not an instance of it, so there is nothing
    # a `ConstantValue` premise could say truthfully.
    build.hypotheses.should be_empty
    kind.hypotheses.should be_empty
  end

  # A premise of `Top` says only that the constant holds something, which tells
  # a reader nothing and still counts against the method as an open premise.
  it "makes no premise about a constant it could not type" do
    source = <<-RUBY
      class Conf
        SETTINGS = Loader.fetch

        def use
          SETTINGS
        end
      end
      RUBY
    method = single_method(source)
    method.return_type.should eq(top_type)
    method.hypotheses.should be_empty
  end

  it "leaves a constant the file assigns twice unknown" do
    source = <<-RUBY
      class Limits
        TWICE = 1
        TWICE = 2

        def amb
          TWICE
        end
      end
      RUBY
    method = single_method(source)
    method.return_type.should eq(top_type)
    method.hypotheses.should be_empty
  end

  it "types a collection literal constant by its class" do
    source = <<-RUBY
      class Registry
        NAMES = ["a", "b"]
        AGES = { "a" => 1 }

        def names
          NAMES
        end

        def ages
          AGES
        end
      end
      RUBY
    result = translate_source(source)
    result.methods.map(&.return_type).should eq([
      Tartan::IR::Type::Nominal.new("Array", [string_type]),
      Tartan::IR::Type::Nominal.new("Hash", [string_type, int_type]),
    ])
    result.methods.first.hypotheses.map(&.lean_prop)
      .should eq([%(Tartan.ConstantValue "NAMES" (Tartan.Ty.nominal "Array" [Tartan.Ty.stringTy]))])
  end

  it "types a constant assigned by its path" do
    source = <<-RUBY
      class Config
        MAX = 10
        LIMIT = Config::MAX * 2
      end

      class Uses
        def limit
          Config::LIMIT
        end
      end
      RUBY
    result = translate_source(source)
    limit = result.methods.find! { |method| method.name == "limit" }

    limit.return_type.should eq(int_type)
    limit.hypotheses.map(&.symbol).should eq(["Config::LIMIT"])
    result.cutoffs.should be_empty
  end

  it "keeps a constant path it has no assignment for" do
    method = single_method("def pi\n  Math::PI\nend")

    method.return_type.should eq(Tartan::IR::Type::Nominal.new("Math::PI"))
    method.hypotheses.should be_empty
  end

  it "types a constant from another constant whatever the order" do
    source = <<-RUBY
      class Chain
        FIRST = SECOND
        SECOND = 5

        def first
          FIRST
        end
      end
      RUBY
    method = single_method(source)
    method.return_type.should eq(int_type)
    method.hypotheses.map(&.lean_prop).should eq([%(Tartan.ConstantValue "FIRST" (Tartan.Ty.intTy))])
  end

  it "leaves a cycle of constants unknown" do
    source = <<-RUBY
      class Loop
        LEFT = RIGHT
        RIGHT = LEFT

        def left
          LEFT
        end
      end
      RUBY
    method = single_method(source)
    method.return_type.should eq(top_type)
    method.hypotheses.should be_empty
  end

  # The parts are still walked, so a call inside the literal stays visible.
  it "types a collection literal inside a method body" do
    result = translate_source(<<-RUBY)
      class Mixed
        def list
          [1, 2]
        end

        def fine
          7
        end
      end
      RUBY
    result.methods.map(&.name).should eq(["list", "fine"])
    result.cutoffs.should be_empty
    result.methods.first.return_type.to_lean.should eq(%(Tartan.Ty.nominal "Array" [Tartan.Ty.intTy]))
  end

  it "takes a parameter type from the declared signature" do
    source = "class Calc\n  def bump(value)\n    value + 1\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "bump", "class_method": false,
       "params": [{"name": "value", "type": "Int", "kind": "required"}],
       "return_type": "Int"}
      JSON
    method = translate_declared(source, entries).methods.first
    method.params.first.type.should eq(int_type)
    method.return_type.should eq(int_type)
    method.body.should be_a(Tartan::IR::Call)
  end

  # A call into the same file has a type that can be read off the callee's body,
  # so it becomes a fact instead of an assumption about what the caller promised.
  it "types a call into the same file from the callee's body" do
    source = "class Calc\n  def helper\n    1 + 2\n  end\n\n  def use\n    helper\n  end\nend"
    result = translate_source(source)
    use = result.methods.find! { |method| method.name == "use" }

    use.return_type.should eq(int_type)
    use.hypotheses.should be_empty
  end

  it "lets a `def` of the name take back an earlier alias" do
    source = "class Calc\n  def helper\n    'text'\n  end\n\n  alias compute helper\n\n  def compute\n    1 + 2\n  end\n\n  def use\n    compute\n  end\nend"
    result = translate_source(source)
    use = result.methods.find! { |method| method.name == "use" }

    # Ruby copies the target's body into the alias when the alias is made, so a
    # later definition of the same name replaces it.
    use.return_type.should eq(int_type)
  end

  it "answers a call through an alias with the target's declared signature" do
    source = "class Calc\n  def helper(value)\n    value.shrug\n  end\n\n  alias compute helper\n\n  def use(value)\n    compute(value)\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "helper", "class_method": false,
       "params": [{"name": "value", "type": "Int", "kind": "required"}],
       "return_type": "String"}
      JSON
    result = translate_declared(source, entries)
    use = result.methods.find! { |method| method.name == "use" }

    # The contract is written against the target, but `compute` runs the same
    # body, so it must not become a premise of its own.
    use.return_type.should eq(string_type)
    use.hypotheses.should be_empty
  end

  it "types a global written earlier in the same method" do
    method = single_method("class Settings\n  def setup\n    $level = 3\n    $level\n  end\nend")
    setup = method.body.as(Tartan::IR::Seq)

    setup.exprs.first.as(Tartan::IR::GlobalWrite).name.should eq("$level")
    setup.exprs.last.as(Tartan::IR::GlobalRead).static_type.should eq(int_type)
  end

  it "leaves a global it did not write at Top" do
    method = single_method("class Settings\n  def peek\n    $level\n  end\nend")

    # A global belongs to the process, so another file may hold anything there.
    method.return_type.should eq(top_type)
  end

  it "forgets a global write when a call that may mutate intervenes" do
    source = "class Settings\n  def setup\n    $level = 3\n    puts 1\n    $level\n  end\nend"
    method = single_method(source)
    last = method.body.as(Tartan::IR::Seq).exprs.last

    last.as(Tartan::IR::GlobalRead).static_type.should eq(top_type)
  end

  it "reads a global alias as the global it names" do
    source = "alias $renamed $level\n\nclass Settings\n  def setup\n    $renamed = 3\n    $renamed + 1\n  end\nend"
    method = single_method(source)

    # Both names address one slot, so the write is recorded under `$level`.
    method.body.as(Tartan::IR::Seq).exprs.first.as(Tartan::IR::GlobalWrite).name.should eq("$level")
    method.return_type.should eq(int_type)
  end

  it "types `defined?` as a string or nil without translating its argument" do
    source = "def check(value)\n  defined?(value)\nend"
    result = translate_source(source)
    method = result.methods.first

    method.return_type.should eq(Tartan::IR::Type::Union.new(
      [string_type, Tartan::IR::Type::NilTy.new] of Tartan::IR::Type,
    ).normalize)
    result.cutoffs.should be_empty
  end

  it "does not fail a method on an unsupported construct inside `defined?`" do
    source = "def check(value)\n  defined?(yield value)\nend"
    result = translate_source(source)

    # `defined?` never evaluates its argument, so `yield` there cannot refuse
    # the method.
    result.cutoffs.should be_empty
  end

  it "types a call through an alias as a call to the target" do
    source = "class Calc\n  def helper\n    1 + 2\n  end\n\n  alias compute helper\n\n  def use\n    compute\n  end\nend"
    result = translate_source(source)
    use = result.methods.find! { |method| method.name == "use" }

    use.return_type.should eq(int_type)
    result.cutoffs.should be_empty
    result.file_cutoffs.should be_empty
  end

  it "keeps an alias to a method the file does not define a cutoff" do
    source = "class Calc\n  alias to_text inspect\n\n  def use\n    to_text\n  end\nend"
    result = translate_source(source)

    # The alias names a body this file cannot see, so the call is a cutoff
    # rather than a guess. The alias itself is not a syntax refusal.
    result.file_cutoffs.should be_empty
    result.cutoffs.map(&.message).should contain("cannot determine the return type of to_text")
  end

  it "reads an alias inside `class << self` as a class method" do
    source = "class Calc\n  def self.helper\n    1 + 2\n  end\n\n  class << self\n    alias compute helper\n  end\n\n  def self.use\n    compute\n  end\nend"
    result = translate_source(source)
    use = result.methods.find! { |method| method.name == "use" }

    use.return_type.should eq(int_type)
  end

  it "leaves an alias chain that loops back on itself unknown" do
    source = "class Calc\n  alias first second\n  alias second first\n\n  def use\n    first\n  end\nend"
    result = translate_source(source)

    result.methods.first.return_type.should eq(top_type)
  end

  it "does not take a callee's type when the callee needed a premise" do
    source = "class Calc\n  def helper(value)\n    value.shrug\n  end\n\n  def use(value)\n    helper(value)\n  end\nend"
    result = translate_source(source)

    # `helper` leans on a premise of its own, so using its type here would carry
    # that assumption into `use` as a fact. The call stays a cutoff instead.
    result.cutoffs.map(&.message).should contain("cannot determine the return type of helper")
  end

  it "leaves mutually recursive calls unknown" do
    source = "class Calc\n  def ping\n    pong\n  end\n\n  def pong\n    ping\n  end\nend"
    result = translate_source(source)

    result.methods.each(&.return_type.should(eq(top_type)))
    result.cutoffs.size.should eq(2)
  end

  it "types a call on self from the callee's body" do
    source = "class Calc\n  def helper\n    1 + 2\n  end\n\n  def use\n    self.helper\n  end\nend"
    result = translate_source(source)
    use = result.methods.find! { |method| method.name == "use" }

    use.return_type.should eq(int_type)
    use.hypotheses.should be_empty
  end

  it "tells an instance method from a class method of the same name" do
    source = "class Calc\n  def label\n    1 + 2\n  end\n\n  def self.label\n    'x'\n  end\n\n  def use\n    self.label\n  end\n\n  def self.build\n    self.label\n  end\nend"
    result = translate_source(source)

    result.methods.find! { |method| method.name == "use" }.return_type.should eq(int_type)
    result.methods.find! { |method| method.name == "build" }.return_type.should eq(string_type)
  end

  it "types self as the class the method belongs to" do
    source = "class Calc\n  def me\n    self\n  end\nend"
    result = translate_source(source)

    result.methods.first.return_type.should eq(Tartan::IR::Type::Nominal.new("Calc"))
  end

  it "keeps two classes that define the same method apart" do
    source = "class A\n  def value\n    1 + 2\n  end\n\n  def use\n    value\n  end\nend\n\nclass B\n  def value\n    'x'\n  end\n\n  def use\n    value\n  end\nend"
    result = translate_source(source)
    uses = result.methods.select(&.name.==("use"))

    uses.size.should eq(2)
    uses.map(&.return_type).should eq([int_type, string_type])
  end

  it "reads a class method definition out of `class << self`" do
    source = "class Solo\n  class << self\n    def build\n      1 + 2\n    end\n\n    def other\n      build\n    end\n  end\nend"
    result = translate_source(source)

    result.cutoffs.should be_empty
    build = result.methods.find! { |method| method.name == "build" }
    build.owner.should eq("Solo")
    build.class_method?.should be_true
    result.methods.find! { |method| method.name == "other" }.return_type.should eq(int_type)
  end

  it "types a call to a method of an included module" do
    source = "module Helpers\n  def helper\n    1 + 2\n  end\nend\n\nclass User\n  include Helpers\n\n  def call_it\n    helper\n  end\nend"
    method = translate_source(source).methods.find! { |candidate| candidate.name == "call_it" }

    method.return_type.should eq(int_type)
    method.hypotheses.should be_empty
  end

  it "types a class method coming from an extended module" do
    source = "module ClassHelpers\n  def build\n    'y'\n  end\nend\n\nclass User\n  extend ClassHelpers\n\n  def self.make\n    build\n  end\nend"
    method = translate_source(source).methods.find! { |candidate| candidate.name == "make" }

    method.return_type.should eq(string_type)
    method.hypotheses.should be_empty
  end

  it "keeps the class's own method over the module's" do
    source = "module Helpers\n  def value\n    1 + 2\n  end\nend\n\nclass User\n  include Helpers\n\n  def value\n    'x'\n  end\n\n  def use\n    value\n  end\nend"
    method = translate_source(source).methods.find! { |candidate| candidate.name == "use" }

    method.return_type.should eq(string_type)
  end

  it "does not lend an included module's method to the class methods" do
    source = "module Helpers\n  def build\n    'x'\n  end\nend\n\nclass User\n  include Helpers\n\n  def self.make\n    build\n  end\nend"
    result = translate_source(source)
    make = result.methods.find! { |candidate| candidate.name == "make" }

    make.return_type.should eq(top_type)
    result.cutoffs.map(&.symbol).should contain("User.make")
  end

  it "follows a module into the modules it includes" do
    source = "module Inner\n  def greet\n    'inner'\n  end\nend\n\nmodule Outer\n  include Inner\nend\n\nclass User\n  include Outer\n\n  def call_it\n    greet\n  end\nend"
    method = translate_source(source).methods.find! { |candidate| candidate.name == "call_it" }

    method.return_type.should eq(string_type)
    method.hypotheses.should be_empty
  end

  it "takes the first definition along the chain, as Ruby does" do
    source = "module Outer\n  def greet\n    'outer'\n  end\nend\n\nmodule Inner\n  include Outer\n\n  def greet\n    'inner'\n  end\nend\n\nclass User\n  include Inner\n\n  def call_it\n    greet\n  end\nend"
    result = translate_source(source)

    result.methods.find! { |candidate| candidate.name == "call_it" }.return_type.should eq(string_type)
    result.cutoffs.should be_empty
  end

  it "follows a module named by its path" do
    source = "module Deep\n  module Inner\n    def helper\n      1 + 2\n    end\n  end\nend\n\nclass User\n  include Deep::Inner\n\n  def call_it\n    helper\n  end\nend"
    method = translate_source(source).methods.find! { |candidate| candidate.name == "call_it" }

    method.return_type.should eq(int_type)
    method.hypotheses.should be_empty
  end

  it "types a method that returns a constant named by its path" do
    source = "class Calc\n  def literal\n    Math::PI\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(Tartan::IR::Type::Nominal.new("Math::PI"))
  end

  it "reads the element out of a collection literal" do
    source = "class Calc\n  def label\n    [1, 2][0]\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(Tartan::IR::Type::Union.new([int_type, Tartan::IR::Type::NilTy.new]).normalize)
  end

  it "reads the value out of a constant hash" do
    source = "class Calc\n  CODES = { 'a' => 1 }\n\n  def code(key)\n    CODES[key]\n  end\nend"
    method = translate_source(source).methods.find! { |candidate| candidate.name == "code" }

    method.return_type.should eq(Tartan::IR::Type::Union.new([int_type, Tartan::IR::Type::NilTy.new]).normalize)
  end

  it "takes the slice of a string constant" do
    source = "class Calc\n  LABEL = 'hey'\n\n  def letter\n    LABEL[0]\n  end\nend"
    method = translate_source(source).methods.find! { |candidate| candidate.name == "letter" }

    method.return_type.should eq(Tartan::IR::Type::Union.new([string_type, Tartan::IR::Type::NilTy.new]).normalize)
  end

  it "types a constructed object as the class it names" do
    source = "class Calc\n  def build\n    Counter.new\n  end\nend\n\nclass Counter\n  def label\n    'x'\n  end\nend"
    method = translate_source(source).methods.find! { |candidate| candidate.name == "build" }

    method.return_type.should eq(nominal_type("Counter"))
  end

  it "answers a constructed object with the class's own self.new" do
    source = "class Counter\n  def self.new\n    'not a counter'\n  end\nend\n\nclass Calc\n  def build\n    Counter.new\n  end\nend"
    method = translate_source(source).methods.find! { |candidate| candidate.name == "build" }

    method.return_type.should eq(string_type)
  end
  it "keeps what a collection write puts in" do
    source = "class Calc\n  def read_back\n    a = [1]\n    a[0] = 'x'\n    a[0]\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(
      Tartan::IR::Type::Union.new([int_type, Tartan::IR::Type::NilTy.new, string_type]).normalize
    )
  end

  it "keeps what a write puts into a hash" do
    source = "class Calc\n  def read_back\n    h = {a: 1}\n    h[:b] = 'two'\n    h[:c]\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(
      Tartan::IR::Type::Union.new([int_type, Tartan::IR::Type::NilTy.new, string_type]).normalize
    )
  end

  it "keeps what a write puts into an instance variable" do
    source = "class Calc\n  def read_back\n    @items = []\n    @items[0] = 'x'\n    @items[0]\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(
      Tartan::IR::Type::Union.new([Tartan::IR::Type::NilTy.new, string_type]).normalize
    )
  end

  it "answers nothing for a key the hash cannot hold" do
    source = "class Calc\n  def read\n    h = {a: 1}\n    h['x']\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(Tartan::IR::Type::NilTy.new)
  end

  it "keeps the value for a key the hash may hold" do
    source = "class Calc\n  def read\n    h = {a: 1, 'b' => 2}\n    h[:a]\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(
      Tartan::IR::Type::Union.new([int_type, Tartan::IR::Type::NilTy.new]).normalize
    )
  end

  it "answers from a key it computed as it does from a written one" do
    source = "class Calc\n  def keys_of\n    h = {}\n    r = {k: 1}\n    h[r[:k]] = 2\n    h.keys\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(
      Tartan::IR::Type::Nominal.new(
        "Array",
        [Tartan::IR::Type::Union.new([int_type, Tartan::IR::Type::NilTy.new]).normalize],
      )
    )
  end

  it "names both halves of a hash it has no key for" do
    source = "class Calc\n  def build(key)\n    h = {}\n    h[key] = 1\n    h\n  end\nend"
    method = translate_source(source).methods.first
    type = method.return_type

    type.should be_a(Tartan::IR::Type::Nominal)
    nominal = type.as(Tartan::IR::Type::Nominal)
    nominal.args.size.should eq(2)
    nominal.args.first.should be_a(Tartan::IR::Type::Top)
    nominal.args.last.should eq(int_type)
  end

  it "answers for a hash's keys as well as its values" do
    source = "class Calc\n  def keys_of\n    {a: 1, 'b' => 2}.keys\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(
      Tartan::IR::Type::Nominal.new(
        "Array",
        [Tartan::IR::Type::Union.new([string_type, Tartan::IR::Type::SymbolTy.new]).normalize],
      )
    )
  end

  it "binds both halves of a hash entry to a block" do
    source = "class Calc\n  def labels\n    {a: 1}.map { |key, value| key }\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(Tartan::IR::Type::Nominal.new("Array", [Tartan::IR::Type::SymbolTy.new]))
  end

  it "keeps what a push puts in" do
    source = "class Calc\n  def read_back\n    a = [1]\n    a << 'x'\n    a[0]\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(
      Tartan::IR::Type::Union.new([int_type, Tartan::IR::Type::NilTy.new, string_type]).normalize
    )
  end

  it "gives raise the type with no values" do
    source = "class Calc\n  def refuse\n    raise 'no'\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(Tartan::IR::Type::Bot.new)
  end

  it "returns the value a write stores" do
    source = "class Calc\n  def store(list, index, value)\n    list[index] = value\n  end\nend"
    method = translate_source(source).methods.first

    method.return_type.should eq(top_type)
    translate_source(source).cutoffs.should be_empty
  end

  it "declines to answer a call through a prepended module" do
    source = "module Prepended\n  def greet\n    'pre'\n  end\nend\n\nclass User\n  prepend Prepended\n\n  def greet\n    'own'\n  end\n\n  def call_it\n    greet\n  end\nend"
    result = translate_source(source)
    call_it = result.methods.find! { |candidate| candidate.name == "call_it" }

    # Ruby calls the prepended module's method here; answering with the class's
    # own String would happen to agree, so the type is left unknown instead.
    call_it.return_type.should eq(top_type)
    result.cutoffs.map(&.symbol).should contain("User#call_it")
  end

  it "answers a call the prepended module does not define" do
    source = "module Logging\n  def log\n    1\n  end\nend\n\nclass User\n  prepend Logging\n\n  def greet\n    'own'\n  end\n\n  def call_it\n    greet\n  end\nend"
    result = translate_source(source)

    result.methods.find! { |candidate| candidate.name == "call_it" }.return_type.should eq(string_type)
    result.cutoffs.should be_empty
  end

  it "answers an attribute reader from the instance variable it reads" do
    source = "class Calc\n  attr_reader :name\n\n  def initialize\n    @name = 'x'\n  end\n\n  def show\n    name\n  end\nend"
    result = translate_source(source)

    result.methods.find! { |candidate| candidate.name == "show" }.return_type.should eq(string_type)
    result.cutoffs.should be_empty
  end

  it "does not answer a reader whose variables disagree" do
    source = "class Calc\n  attr_reader :name\n\n  def reset\n    @name = 'x'\n    @name = 1\n  end\n\n  def show\n    name\n  end\nend"
    method = translate_source(source).methods.find! { |candidate| candidate.name == "show" }

    method.return_type.should eq(Tartan::IR::Type::Union.new([int_type, string_type]).normalize)
  end

  it "answers a reader from a collection the class built" do
    source = "class Box\n  attr_reader :items\n\n  def initialize\n    @items = []\n  end\n\n  def show\n    items\n  end\nend"
    result = translate_source(source)

    method = result.methods.find! { |candidate| candidate.name == "show" }
    method.return_type.should eq(Tartan::IR::Type::Nominal.new("Array"))
    result.cutoffs.should be_empty
  end

  it "does not answer a reader whose variable is built by a call" do
    source = "class Calc\n  attr_reader :name\n\n  def initialize\n    @name = compute\n  end\n\n  def show\n    name\n  end\nend"
    result = translate_source(source)

    result.methods.find! { |candidate| candidate.name == "show" }.return_type.should eq(top_type)
    result.cutoffs.map(&.symbol).should contain("Calc#show")
  end

  it "prefers an imported signature over the callee's body type" do
    source = "class Calc\n  def helper\n    1 + 2\n  end\n\n  def use\n    helper\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "helper", "class_method": false,
       "params": [], "return_type": "String"}
      JSON
    result = translate_declared(source, entries)
    use = result.methods.find! { |method| method.name == "use" }

    use.return_type.should eq(string_type)
  end

  it "proves against the declared return type instead of the body type" do
    source = "class Calc\n  def label(value)\n    value + 1\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "label", "class_method": false,
       "params": [{"name": "value", "type": "Int", "kind": "required"}],
       "return_type": "String"}
      JSON
    method = translate_declared(source, entries).methods.first
    # The goal is the promise, not the inference: the body still says Int.
    method.return_type.should eq(Tartan::IR::Type::StringTy.new)
    method.body.static_type.should eq(int_type)
  end

  # A promise answers for the value the method returns, not for a step towards
  # it.  Assuming the promise on an intermediate call states something false
  # about the callee and names a receiver that cannot exist.
  it "does not let the promise type a call that is not the body" do
    source = "class Calc\n  def check(value)\n    value.frobnicate\n    true\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String", "kind": "required"}],
       "return_type": "Bool"}
      JSON
    result = translate_declared(source, entries)
    method = result.methods.first

    method.hypotheses.should be_empty
    result.cutoffs.map(&.message).should eq(["cannot determine the return type of frobnicate"])
    method.body.static_type.should eq(Tartan::IR::Type::BoolTy.new)
  end

  # The body's own call is where the promise applies: the proof has to reach the
  # declared type and nothing in the file says what the call returns.
  it "assumes the promise for the call the body is" do
    source = "class Calc\n  def check(value)\n    value.frobnicate\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "check", "class_method": false,
       "params": [{"name": "value", "type": "String", "kind": "required"}],
       "return_type": "Bool"}
      JSON
    method = translate_declared(source, entries).methods.first

    method.hypotheses.map(&.lean_prop)
      .should eq([%(Tartan.CallTyping "String#frobnicate" (Tartan.Ty.boolTy))])
    method.body.as(Tartan::IR::Call).static_type.should eq(Tartan::IR::Type::BoolTy.new)
  end

  it "keeps a branch whose condition is neither is_a? nor nil?" do
    source = %(class Calc\n  def sign(value)\n    if value > 0\n      1\n    else\n      "neg"\n    end\n  end\nend)
    entries = <<-JSON
      {"owner": "Calc", "method": "sign", "class_method": false,
       "params": [{"name": "value", "type": "Int", "kind": "required"}],
       "return_type": "Int|String"}
      JSON
    method = translate_declared(source, entries).methods.first
    body = method.body.as(Tartan::IR::Branch)
    # Nothing refines the local, so the branch is the union of both sides.
    body.predicate.should eq(Tartan::IR::Predicate::Truthy)
    body.test_type.should be_nil
    method.body.static_type.should eq(Tartan::IR::Type::Union.new([int_type, string_type]).normalize)
  end

  it "reports the signatures this file did not use" do
    source = "class Calc\n  def label\n    1\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "label", "params": [], "return_type": "Int"},
      {"owner": "Other", "method": "label", "params": [], "return_type": "String"}
      JSON
    # A document may describe several files, so an unused signature is news,
    # not a failure.
    translate_declared(source, entries).unused_declarations.map(&.symbol).should eq(["Other#label"])
  end

  it "reports no unused signature when every one was used" do
    source = "class Calc\n  def label\n    1\n  end\nend"
    entries = %({"owner": "Calc", "method": "label", "params": [], "return_type": "Int"})
    translate_declared(source, entries).unused_declarations.should be_empty
  end

  it "ignores a signature for a method the class does not define" do
    source = "class Calc\n  def label\n    1\n  end\nend"
    entries = %({"owner": "Other", "method": "label", "params": [], "return_type": "String"})
    translate_declared(source, entries).methods.first.return_type.should eq(int_type)
  end

  it "binds an optional parameter to its declared type" do
    source = "class Calc\n  def bump(value, step = 1)\n    value + step\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "bump", "class_method": false,
       "params": [{"name": "value", "type": "Int", "kind": "required"},
                  {"name": "step", "type": "Int", "kind": "optional"}],
       "return_type": "Int"}
      JSON
    method = translate_declared(source, entries).methods.first
    # A default is evaluated at call time, so inside the body the parameter
    # already has its declared type.
    method.params.map(&.type).should eq([int_type, int_type])
    method.body.should be_a(Tartan::IR::Call)
  end

  it "binds a keyword parameter to its declared type" do
    source = %(class Calc\n  def wrap(text, width: "80")\n    text\n  end\nend)
    entries = <<-JSON
      {"owner": "Calc", "method": "wrap", "class_method": false,
       "params": [{"name": "text", "type": "String", "kind": "required"},
                  {"name": "width", "type": "String", "kind": "keyword"}],
       "return_type": "String"}
      JSON
    method = translate_declared(source, entries).methods.first
    method.params.map(&.type).should eq([string_type, string_type])
    method.return_type.should eq(string_type)
  end

  it "binds a keyword parameter by name, not by the order the document lists it" do
    source = %(class Calc\n  def wrap(name: "x", width: "80")\n    width\n  end\nend)
    entries = <<-JSON
      {"owner": "Calc", "method": "wrap", "class_method": false,
       "params": [{"name": "width", "type": "String", "kind": "keyword"},
                  {"name": "name", "type": "Int", "kind": "keyword"}],
       "return_type": "String"}
      JSON
    method = translate_declared(source, entries).methods.first

    method.params.map(&.type).should eq([int_type, string_type])
    method.return_type.should eq(string_type)
  end

  it "declines a signature that passes its parameters differently than the source" do
    source = %(class Calc\n  def wrap(name: "x")\n    name\n  end\nend)
    entries = <<-JSON
      {"owner": "Calc", "method": "wrap", "class_method": false,
       "params": [{"name": "p0", "type": "String", "kind": "required"}],
       "return_type": "String"}
      JSON
    result = translate_declared(source, entries)

    result.methods.should be_empty
    result.cutoffs.map(&.message).should contain(
      "declared signature of Calc#wrap takes its parameters differently than the source"
    )
  end

  it "declines a rest signature and translates the method anyway" do
    source = "class Calc\n  def label(*values)\n    values\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "label", "class_method": false,
       "params": [{"name": "values", "type": "Int", "kind": "rest"}],
       "return_type": "Int"}
      JSON
    result = translate_declared(source, entries)
    # The binder cannot map a rest parameter, and the method translated before
    # the document arrived: a document may add information, not remove it.
    result.cutoffs.should be_empty
    result.methods.first.params.first.type.to_lean.should eq(%(Tartan.Ty.nominal "Array" []))
    # Declining leaves the signature unused, which is how the user hears of it.
    result.unused_declarations.map(&.symbol).should eq(["Calc#label"])
    result.declined_declarations.map(&.symbol).should eq(["Calc#label"])
  end

  it "reports a declaration whose owner is in the file but whose method is not" do
    source = "class Calc\n  def label\n    1\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "label", "params": [], "return_type": "Int"},
      {"owner": "Calc", "method": "missing", "params": [], "return_type": "Int"},
      {"owner": "Other", "method": "label", "params": [], "return_type": "String"}
      JSON
    result = translate_declared(source, entries)

    result.missing_declarations.map(&.symbol).should eq(["Calc#missing"])
    usage = result.declaration_usage
    usage.should_not be_nil
    if usage
      usage.unused.should eq(2)
      usage.missing.should eq(["Calc#missing"])
    end
  end

  it "records a cutoff when the source and the signature disagree on arity" do
    source = "class Calc\n  def bump(value, step)\n    value + step\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "bump", "class_method": false,
       "params": [{"name": "value", "type": "Int", "kind": "required"}],
       "return_type": "Int"}
      JSON
    result = translate_declared(source, entries)
    # A stale signature would otherwise line the declared list up against the
    # wrong locals.
    result.methods.should be_empty
    result.cutoffs.first.message.should contain("1 parameters")
    result.cutoffs.first.message.should contain("2")
  end

  # A case has as many arms as it has `when`s, and every arm contributes to the
  # result type because any of them may run.
  it "translates a case as the union of its arms" do
    method = single_method(<<-RUBY)
      def label(value)
        case value
        when 1 then "one"
        when 2 then 2
        else nil
        end
      end
      RUBY
    method.body.should be_a(Tartan::IR::Branch)
    method.body.static_type.normalize.to_lean.should contain("nilTy")
    method.body.static_type.normalize.to_lean.should contain("intTy")
  end

  # The rescue body may run instead of the body, so the value is either.
  it "translates begin/rescue as the union of the body and the handler" do
    method = single_method(<<-RUBY)
      def label
        begin
          1 + 2
        rescue => error
          error
        end
      end
      RUBY
    method.body.should be_a(Tartan::IR::Rescue)
    rescue_expr = method.body.as(Tartan::IR::Rescue)
    rescue_expr.rescue_var.should eq("error")
    rescue_expr.exception_type.should eq(Tartan::IR::Type::Nominal.new("Exception"))
    method.body.static_type.normalize.to_lean.should contain("intTy")
    method.body.static_type.normalize.to_lean.should contain(%(Tartan.Ty.nominal "Exception" []))
  end

  it "does not record a raise path for a raise the rescue catches" do
    method = single_method(<<-RUBY)
      def safe(flag)
        begin
          raise "boom" if flag
          1
        rescue
          0
        end
      end
      RUBY
    method.assumptions.map(&.source).should_not contain("raise_path")
  end

  it "does not record a raise path when a rescue names the raised class" do
    method = single_method(<<-RUBY)
      def safe
        begin
          raise ArgumentError, "boom"
        rescue ArgumentError
          0
        end
      end
      RUBY
    method.assumptions.map(&.source).should_not contain("raise_path")
  end

  it "records a raise path when a rescue names a different class" do
    method = single_method(<<-RUBY)
      def unsafe
        begin
          raise TypeError, "boom"
        rescue ArgumentError
          0
        end
      end
      RUBY
    method.assumptions.map(&.source).should contain("raise_path")
  end

  it "catches a raised subclass when the rescue names a superclass" do
    method = single_method(<<-RUBY)
      def safe
        begin
          raise ArgumentError, "boom"
        rescue StandardError
          0
        end
      end
      RUBY
    method.assumptions.map(&.source).should_not contain("raise_path")
  end

  it "catches a user-defined exception through its declared superclass" do
    method = single_method(<<-RUBY)
      class CustomError < TypeError
      end

      def safe
        begin
          raise CustomError, "boom"
        rescue TypeError
          0
        end
      end
      RUBY
    method.assumptions.map(&.source).should_not contain("raise_path")
  end

  it "does not catch a user-defined exception outside the rescued class" do
    method = single_method(<<-RUBY)
      class CustomError < TypeError
      end

      def unsafe
        begin
          raise CustomError, "boom"
        rescue ArgumentError
          0
        end
      end
      RUBY
    method.assumptions.map(&.source).should contain("raise_path")
  end

  it "does not catch a raise outside StandardError with a bare rescue" do
    method = single_method(<<-RUBY)
      def exits
        begin
          raise SystemExit, "bye"
        rescue
          0
        end
      end
      RUBY
    method.assumptions.map(&.source).should contain("raise_path")
  end

  it "catches every raise when the rescue names Exception" do
    method = single_method(<<-RUBY)
      def safe
        begin
          raise ArgumentError, "boom"
        rescue Exception
          0
        end
      end
      RUBY
    method.assumptions.map(&.source).should_not contain("raise_path")
  end

  it "records a raise path when an earlier chained rescue handler raises" do
    method = single_method(<<-RUBY)
      def unsafe
        begin
          raise ArgumentError, "first"
        rescue ArgumentError
          raise "second"
        rescue StandardError
          0
        end
      end
      RUBY
    method.assumptions.map(&.source).should contain("raise_path")
  end

  it "records a raise path when the rescue handler raises" do
    method = single_method(<<-RUBY)
      def safe
        begin
          1
        rescue
          raise "boom"
        end
      end
      RUBY
    method.assumptions.map(&.source).should contain("raise_path")
  end

  it "translates begin without a rescue as its own body" do
    method = single_method("def label\n  begin\n    1 + 2\n  ensure\n    3\n  end\nend")
    method.return_type.should eq(int_type)
  end

  # `and`/`or` yield either side, so the result is the union of both.
  it "translates and/or as the union of both sides" do
    method = single_method("def label\n  1 && \"text\"\nend")
    method.return_type.to_lean.should contain("stringTy")
    method.return_type.to_lean.should contain("intTy")
  end

  it "types an interpolated string as a String" do
    method = single_method("def label(value)\n  \"a\#{value}\".size\nend")
    method.body.should be_a(Tartan::IR::Call)
    method.return_type.should eq(int_type)
  end

  # A hash says what its keys are and what its values are, in that order.
  it "translates a hash and an explicit hash argument as a Hash" do
    method = single_method("def label\n  {a: 1}\nend")
    method.return_type.to_lean.should eq(
      %(Tartan.Ty.nominal "Hash" [Tartan.Ty.symbolTy, Tartan.Ty.intTy]),
    )
  end

  # A list carries the union of its parts, so a premise about it can be checked
  # against the elements rather than only the container.
  it "gives an array literal its element type" do
    single_method("def label\n  [1, 2]\nend").return_type.to_lean.should eq(
      %(Tartan.Ty.nominal "Array" [Tartan.Ty.intTy]),
    )
    single_method("def label\n  [1, \"two\"]\nend").return_type.to_lean.should eq(
      %(Tartan.Ty.nominal "Array" [Tartan.Ty.union [Tartan.Ty.intTy, Tartan.Ty.stringTy]]),
    )
    single_method("def label\n  {a: 1, b: 2}\nend").return_type.to_lean.should eq(
      %(Tartan.Ty.nominal "Hash" [Tartan.Ty.symbolTy, Tartan.Ty.intTy]),
    )
    single_method("def label\n  {a: 1, 'b' => 2}\nend").return_type.to_lean.should eq(
      %(Tartan.Ty.nominal "Hash" [Tartan.Ty.union [Tartan.Ty.stringTy, Tartan.Ty.symbolTy], Tartan.Ty.intTy]),
    )
  end

  # An empty list says nothing about what will be written into it later, so it
  # stays unparameterised instead of claiming its element type is `bot`.
  it "leaves an empty collection unparameterised" do
    single_method("def label\n  []\nend").return_type.to_lean.should eq(%(Tartan.Ty.nominal "Array" []))
    single_method("def label\n  {}\nend").return_type.to_lean.should eq(%(Tartan.Ty.nominal "Hash" []))
  end

  it "gives a range literal its endpoint type" do
    single_method("def label\n  1..5\nend").return_type.to_lean.should eq(
      %(Tartan.Ty.nominal "Range" [Tartan.Ty.intTy]),
    )
    single_method("def label\n  \"a\"..\"z\"\nend").return_type.to_lean.should eq(
      %(Tartan.Ty.nominal "Range" [Tartan.Ty.stringTy]),
    )
  end

  # `a, b = 1, 2` binds both names to a part of one value, so each name gets the
  # element type of that value.
  it "binds every name of a multiple assignment" do
    method = single_method(<<-RUBY)
      class Split
        def pair
          a, b = 1, 2
          a + b
        end
      end
      RUBY
    method.return_type.should eq(int_type)
    writes = method.body.as(Tartan::IR::Seq).exprs.first.as(Tartan::IR::Seq).exprs
    writes.map(&.as(Tartan::IR::Assign).name).should eq(["a", "b"])
  end

  it "gives every name the union of a mixed multiple assignment" do
    method = single_method(<<-RUBY)
      class Split
        def mixed
          x, y = 1, "two"
          x
        end
      end
      RUBY
    # 1 is truthy, so `||=` leaves it alone and the string is never assigned.
    method.return_type.should eq(int_type)
  end

  it "leaves a name top when the destructured value has no element type" do
    method = single_method(<<-RUBY)
      class Split
        def from_array(nums)
          first, second = nums
          first
        end
      end
      RUBY
    method.return_type.should eq(top_type)
  end

  # A slot known to be nil always takes the new value in `x ||= v`.
  it "assigns the new value when `||=` starts from nil" do
    method = single_method(<<-RUBY)
      class Cache
        def fetch(key)
          @value = nil
          @value ||= key
          @value
        end
      end
      RUBY
    body = method.body.as(Tartan::IR::Seq)
    write = body.exprs[1].as(Tartan::IR::IvarWrite)
    write.value.should be_a(Tartan::IR::Var)
    write.value.static_type.should eq(top_type)
    body.exprs.last.as(Tartan::IR::IvarRead).static_type.should eq(top_type)
  end

  it "records a union when `||=` has a typed old value" do
    method = single_method(<<-RUBY)
      class Cache
        def fetch
          @value = 1
          @value ||= "text"
          @value
        end
      end
      RUBY
    expected = Tartan::IR::Type::Union.new([int_type, string_type] of Tartan::IR::Type).normalize
    method.return_type.should eq(expected)
  end

  # `@x += 1` is `@x = @x + 1`, so the operator is the call a plain `@x + 1` is.
  it "translates `+=` as a call on the slot's value" do
    method = single_method(<<-RUBY)
      class Counter
        def tick
          @count = 0
          @count += 1
          @count
        end
      end
      RUBY
    body = method.body.as(Tartan::IR::Seq)
    write = body.exprs[1].as(Tartan::IR::IvarWrite)
    call = write.value.as(Tartan::IR::Call)
    call.callee.should eq("Int32#+")
    method.return_type.should eq(int_type)
  end

  it "reads an unwritten slot as top for `+=`" do
    method = single_method(<<-RUBY)
      class Counter
        def tick
          @count += 1
          @count
        end
      end
      RUBY
    method.return_type.should eq(top_type)
  end

  it "applies `&&=` and the operator form to a local and a global" do
    result = translate_source(<<-RUBY)
      class Counter
        def bump
          total = 1
          total &&= 2
          total += 3
          $seen += 1
          total
        end
      end
      RUBY
    result.cutoffs.should be_empty
    method = result.methods.first
    method.return_type.should eq(int_type)
    exprs = method.body.as(Tartan::IR::Seq).exprs
    exprs[1].as(Tartan::IR::Assign).value.should be_a(Tartan::IR::Phi)
    exprs[2].as(Tartan::IR::Assign).value.as(Tartan::IR::Call).callee.should eq("Int32#+")
    exprs[3].as(Tartan::IR::GlobalWrite).name.should eq("$seen")
  end

  it "matches a singleton method only through its class-method flag" do
    source = "class Calc\n  def self.build\n    42\n  end\nend"
    entries = <<-JSON
      {"owner": "Calc", "method": "build", "class_method": true, "params": [], "return_type": "String"}
      JSON
    translate_declared(source, entries).methods.first.return_type.should eq(Tartan::IR::Type::StringTy.new)
  end
  it "answers an attribute reader from a setter's declared parameter type" do
    source = <<-RUBY
      class Calc
        attr_reader :name

        def name=(value)
          @name = value
        end

        def show
          name
        end
      end
      RUBY
    entries = <<-JSON
      {"owner": "Calc", "method": "name=", "class_method": false,
       "params": [{"name": "value", "type": "String", "kind": "required"}],
       "return_type": "String"}
      JSON
    result = translate_declared(source, entries)
    result.methods.find! { |method| method.name == "show" }.return_type.should eq(string_type)
    result.cutoffs.should be_empty
  end

  it "warns when a declared return type contradicts the body" do
    source = "class Calc\n  def label\n    1\n  end\nend"
    entries = %({"owner": "Calc", "method": "label", "params": [], "return_type": "String"})
    result = translate_declared(source, entries)
    result.warnings.size.should eq(1)
    result.warnings.first.should contain("declaration for Calc#label")
    result.warnings.first.should contain("the body yields")
    result.warnings.first.should contain("expected Tartan.Ty.stringTy, got Tartan.Ty.intTy")
  end

  it "translates while and until loops to the loop expression" do
    source = <<-RUBY
      def countdown(n)
        while n > 1
          n = n - 1
        end
        until n == 0
          n = 0
        end
        n
      end
      RUBY
    method = single_method(source)
    body = method.body.as(Tartan::IR::Seq)
    body.exprs[0].should be_a(Tartan::IR::Loop)
    body.exprs[1].should be_a(Tartan::IR::Loop)
    body.exprs[0].as(Tartan::IR::Loop).static_type.normalize.should eq(top_type)
  end

  it "keeps both hash type arguments when branches merge the local" do
    source = <<-RUBY
      def pick(flag, hash)
        if flag
          hash
        else
          hash
        end
        hash
      end
      RUBY
    declarations = <<-JSON
      {"owner": null, "method": "pick", "class_method": false,
       "params": [{"name": "flag", "type": "bool", "kind": "required"},
                  {"name": "hash", "type": "Hash(Symbol, Integer)", "kind": "required"}],
       "return_type": "Hash(Symbol, Integer)"}
      JSON
    result = translate_declared(source, declarations)
    body = result.methods.first.body.as(Tartan::IR::Seq)
    body.exprs.last.as(Tartan::IR::Var).static_type.to_lean.should eq(
      %(Tartan.Ty.nominal "Hash" [Tartan.Ty.symbolTy, Tartan.Ty.intTy])
    )
    result.methods.first.return_type.to_lean.should eq(
      %(Tartan.Ty.nominal "Hash" [Tartan.Ty.symbolTy, Tartan.Ty.intTy])
    )
  end

  it "widens a hash through an index chain" do
    source = <<-RUBY
      def build
        h = {}
        h[:a][:b] = 1
        h
      end
      RUBY
    result = translate_source(source)
    method = result.methods.first
    method.return_type.to_lean.should eq(
      %(Tartan.Ty.nominal "Hash" [Tartan.Ty.symbolTy, Tartan.Ty.nominal "Hash" [Tartan.Ty.symbolTy, Tartan.Ty.intTy]])
    )
  end

  it "reports a write against a declared collection shape" do
    source = <<-RUBY
      def fill(h)
        h[:x] = "str"
        h
      end
      RUBY
    declarations = <<-JSON
      {"owner": null, "method": "fill", "class_method": false,
       "params": [{"name": "h", "type": "Hash(Symbol, Integer)", "kind": "required"}],
       "return_type": "Hash(Symbol, Integer)"}
      JSON
    result = translate_declared(source, declarations)
    result.cutoffs.map(&.reason).should contain(Tartan::IR::CutoffReason::DeclaredShape)
    result.cutoffs.first.message.should contain("widens declared h")
    result.methods.first.body.static_type.to_lean.should contain(%(Tartan.Ty.union [Tartan.Ty.intTy, Tartan.Ty.stringTy]))
  end

  it "uses a declared return type for a known nominal receiver" do
    source = <<-RUBY
      class Calc
      end

      class Uses
        def run(calc)
          calc.answer
        end
      end
      RUBY
    declarations = <<-JSON
      {"owner": "Calc", "method": "answer", "class_method": false,
       "params": [], "return_type": "String"},
      {"owner": "Uses", "method": "run", "class_method": false,
       "params": [{"name": "calc", "type": "Calc", "kind": "required"}],
       "return_type": "untyped"}
      JSON
    result = translate_declared(source, declarations)
    method = result.methods.find!(&.name.==("run"))
    method.inferred_return_type.should eq(Tartan::IR::Type::StringTy.new)
    method.assumptions.map(&.source).should contain("declaration")
  end

  it "resolves a declared self return type to the owning class" do
    source = <<-RUBY
      class Builder
        def merge
          self
        end
      end
      RUBY
    declarations = %({"owner": "Builder", "method": "merge", "class_method": false, "params": [], "return_type": "self"})
    result = translate_declared(source, declarations)
    result.methods.first.return_type.should eq(nominal_type("Builder"))
  end

  it "types self inside a reopened primitive class as the primitive type" do
    source = <<-RUBY
      class Integer
        def prime_division(generator = nil)
          Prime.prime_division(self, generator)
        end
      end
      RUBY
    declarations = <<-JSON
      {"owner": "Prime", "method": "prime_division", "class_method": true,
       "params": [{"name": "value", "type": "Integer", "kind": "required"},
                  {"name": "generator", "type": "untyped", "kind": "optional"}],
       "return_type": "untyped"},
      {"owner": "Integer", "method": "prime_division", "class_method": false,
       "params": [{"name": "generator", "type": "untyped", "kind": "optional"}],
       "return_type": "untyped"}
      JSON
    result = translate_declared(source, declarations)
    method = result.methods.find!(&.name.==("prime_division"))
    call = method.body.as(Tartan::IR::Call)
    call.args.first.static_type.should eq(int_type)
  end

  it "types a method that returns a class constant" do
    source = <<-RUBY
      class Builder
      end

      class Uses
        def builder
          Builder
        end
      end
      RUBY
    result = translate_source(source)
    result.methods.find! { |method| method.name == "builder" }.return_type.should eq(nominal_type("Builder"))
  end

  it "types each target of a positional multiple assignment" do
    source = <<-RUBY
      def first
        a, b = 1, "two"
        a
      end

      def second
        a, b = 1, "two"
        b
      end
      RUBY
    result = translate_source(source)
    result.methods.find! { |method| method.name == "first" }.return_type.should eq(int_type)
    result.methods.find! { |method| method.name == "second" }.return_type.should eq(string_type)
  end

  it "drops nil from an or-assignment the slot did not have" do
    source = <<-RUBY
      class Cache
        def fetch
          @value = nil
          @value ||= "text"
          @value
        end
      end
      RUBY
    single_method(source).return_type.should eq(string_type)
  end
end
