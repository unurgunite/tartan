require "../../spec_helper"

private def decl_check_type(text : String) : Tartan::IR::Type
  Tartan::Contracts::TypeParser.parse(text)
end

private def decl_check_declarations(methods : String) : Tartan::Contracts::Declarations::Set
  document = <<-JSON
    {"schema_version": 1, "source": "rbs", "source_version": "rbs 4.1.3", "methods": [#{methods}]}
    JSON
  Tartan::Contracts::Declarations.from_json(document)
end

describe Tartan::Contracts::DeclCheck do
  it "accepts the supported declaration shapes" do
    Tartan::Contracts::DeclCheck.check(
      decl_check_type("String | nil"), decl_check_type("nil")
    ).should be_nil
    Tartan::Contracts::DeclCheck.check(
      decl_check_type("Array(String)"), decl_check_type("Array(String)")
    ).should be_nil
    Tartan::Contracts::DeclCheck.check(
      decl_check_type("Tuple(Integer, String)"), decl_check_type("Tuple(Integer, String)")
    ).should be_nil
    Tartan::Contracts::DeclCheck.check(
      decl_check_type("untyped"), decl_check_type("Array(String)")
    ).should be_nil
    Tartan::Contracts::DeclCheck.check(
      decl_check_type("self"), decl_check_type("Integer")
    ).should be_nil
  end

  it "returns the concrete primitive mismatch" do
    reason = Tartan::Contracts::DeclCheck.check(
      decl_check_type("String"), decl_check_type("Integer")
    ).as(Tartan::Contracts::DeclCheck::MismatchReason)

    reason.expected.should eq(Tartan::IR::Type::StringTy.new)
    reason.actual.should eq(Tartan::IR::Type::IntTy.new)
    reason.to_s.should contain("expected Tartan.Ty.stringTy, got Tartan.Ty.intTy")
  end

  it "names the rejected union, nominal argument and tuple position" do
    union = Tartan::Contracts::DeclCheck.check(
      decl_check_type("String | nil"), decl_check_type("Integer")
    ).as(Tartan::Contracts::DeclCheck::UnionReason)
    union.reasons.size.should eq(2)

    argument = Tartan::Contracts::DeclCheck.check(
      decl_check_type("Array(String)"), decl_check_type("Array(nil | String)")
    ).as(Tartan::Contracts::DeclCheck::ElementReason)
    argument.index.should eq(0)
    argument.reason.should be_a(Tartan::Contracts::DeclCheck::MismatchReason)

    name = Tartan::Contracts::DeclCheck.check(
      decl_check_type("Array(String)"), decl_check_type("Set(String)")
    ).as(Tartan::Contracts::DeclCheck::NominalNameReason)
    name.expected.should eq("Array")
    name.actual.should eq("Set")

    arity = Tartan::Contracts::DeclCheck.check(
      decl_check_type("Array(String)"), decl_check_type("Array(String, Integer)")
    ).as(Tartan::Contracts::DeclCheck::NominalArityReason)
    arity.expected.should eq(1)
    arity.actual.should eq(2)

    tuple = Tartan::Contracts::DeclCheck.check(
      decl_check_type("Tuple(Integer)"), decl_check_type("Tuple(Integer, String)")
    ).as(Tartan::Contracts::DeclCheck::TupleArityReason)
    tuple.expected.should eq(1)
    tuple.actual.should eq(2)
  end

  it "checks procedure parameters contravariantly and the return covariantly" do
    Tartan::Contracts::DeclCheck.check(
      decl_check_type("Proc(Integer, untyped)"), decl_check_type("Proc(untyped, String)")
    ).should be_nil
    Tartan::Contracts::DeclCheck.check(
      decl_check_type("Proc(Integer, String)"), decl_check_type("Proc(Integer, String)")
    ).should be_nil

    parameter = Tartan::Contracts::DeclCheck.check(
      decl_check_type("Proc(Integer, untyped)"), decl_check_type("Proc(String, untyped)")
    ).as(Tartan::Contracts::DeclCheck::ElementReason)
    parameter.index.should eq(0)
    parameter.reason.should be_a(Tartan::Contracts::DeclCheck::MismatchReason)

    arity = Tartan::Contracts::DeclCheck.check(
      decl_check_type("Proc(Integer, untyped)"), decl_check_type("Proc(untyped)")
    ).as(Tartan::Contracts::DeclCheck::ProcArityReason)
    arity.expected.should eq(1)
    arity.actual.should eq(0)

    result = Tartan::Contracts::DeclCheck.check(
      decl_check_type("Proc(untyped, Integer)"), decl_check_type("Proc(untyped, String)")
    ).as(Tartan::Contracts::DeclCheck::MismatchReason)
    result.expected.should eq(Tartan::IR::Type::IntTy.new)
    result.actual.should eq(Tartan::IR::Type::StringTy.new)
  end

  it "rejects bot and unsupported constructors without widening to untyped" do
    Tartan::Contracts::DeclCheck.check(
      decl_check_type("bot"), decl_check_type("Integer")
    ).should be_a(Tartan::Contracts::DeclCheck::BotReason)

    intersection = Tartan::IR::Type::Intersection.new([
      Tartan::IR::Type::StringTy.new,
      Tartan::IR::Type::IntTy.new,
    ])
    Tartan::Contracts::DeclCheck.check(
      intersection, decl_check_type("String")
    ).should be_a(Tartan::Contracts::DeclCheck::MismatchReason)

    Tartan::Contracts::DeclCheck.check(
      decl_check_type("Proc(Integer, String)"), decl_check_type("String")
    ).should be_a(Tartan::Contracts::DeclCheck::MismatchReason)
  end

  it "checks the types loaded from a declarations JSON document" do
    set = decl_check_declarations(<<-JSON
      {"owner": "Calc", "method": "label", "class_method": false,
       "params": [{"name": "name", "type": "String | nil", "kind": "required"}],
       "return_type": "Array(String | nil)"}
      JSON
    )
    signature = set.lookup("Calc", "label", false).as(Tartan::Contracts::Declarations::Signature)

    Tartan::Contracts::DeclCheck.check(
      signature.return_type, decl_check_type("Array(nil)")
    ).should be_nil
    Tartan::Contracts::DeclCheck.check(
      signature.params.first.type, decl_check_type("nil")
    ).should be_nil
    Tartan::Contracts::DeclCheck.check(
      signature.return_type, decl_check_type("Array(Integer)")
    ).should be_a(Tartan::Contracts::DeclCheck::ElementReason)
    Tartan::Contracts::DeclCheck.check(
      signature.return_type, decl_check_type("Hash(String, String)")
    ).should be_a(Tartan::Contracts::DeclCheck::NominalNameReason)
  end
end
