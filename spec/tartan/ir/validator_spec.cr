require "../../spec_helper"

describe Tartan::IR::Validator do
  it "accepts a method with bound variables" do
    int = Tartan::IR::Type::IntTy.new
    body = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::IsNil,
      Tartan::IR::Literal.new(nil),
      Tartan::IR::Assign.new("x", Tartan::IR::Literal.new(1)),
      Tartan::IR::Var.new("x", int),
    )
    method = Tartan::IR::Method.new("sample", [] of Tartan::IR::Parameter, int, body)

    Tartan::IR::Validator.new(method).validate.should be_empty
  end

  it "reports unbound variables" do
    int = Tartan::IR::Type::IntTy.new
    method = Tartan::IR::Method.new(
      "sample",
      [] of Tartan::IR::Parameter,
      int,
      Tartan::IR::Return.new(Tartan::IR::Var.new("missing", int)),
    )

    errors = Tartan::IR::Validator.new(method).validate
    errors.should contain("unbound variable: missing")
  end

  it "reports duplicate parameters" do
    int = Tartan::IR::Type::IntTy.new
    method = Tartan::IR::Method.new(
      "sample",
      [
        Tartan::IR::Parameter.new("x", int),
        Tartan::IR::Parameter.new("x", int),
      ],
      int,
      Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
    )

    errors = Tartan::IR::Validator.new(method).validate
    errors.should contain("duplicate parameter: x")
  end

  it "raises a validation error with all findings" do
    int = Tartan::IR::Type::IntTy.new
    method = Tartan::IR::Method.new(
      "",
      [] of Tartan::IR::Parameter,
      int,
      Tartan::IR::Return.new(Tartan::IR::Var.new("missing", int)),
    )

    expect_raises(Tartan::IR::Validator::ValidationError) do
      Tartan::IR::Validator.new(method).validate!
    end
  end

  it "reports empty method and parameter names" do
    int = Tartan::IR::Type::IntTy.new
    method = Tartan::IR::Method.new(
      "",
      [Tartan::IR::Parameter.new("", int)],
      int,
      Tartan::IR::Return.new(Tartan::IR::Literal.new(1)),
    )

    errors = Tartan::IR::Validator.new(method).validate
    errors.should contain("method name must not be empty")
    errors.should contain("parameter name must not be empty")
  end

  it "reports empty assignment and call names" do
    int = Tartan::IR::Type::IntTy.new
    body = Tartan::IR::Return.new(
      Tartan::IR::Call.new("", [Tartan::IR::Assign.new("", Tartan::IR::Literal.new(1))], int)
    )
    method = Tartan::IR::Method.new("sample", [] of Tartan::IR::Parameter, int, body)

    errors = Tartan::IR::Validator.new(method).validate
    errors.should contain("call callee name must not be empty")
    errors.should contain("assignment name must not be empty")
  end

  it "reports each unbound variable once" do
    int = Tartan::IR::Type::IntTy.new
    missing = Tartan::IR::Var.new("missing", int)
    body = Tartan::IR::Return.new(Tartan::IR::Call.new("f", [missing, missing], int))
    method = Tartan::IR::Method.new("sample", [] of Tartan::IR::Parameter, int, body)

    errors = Tartan::IR::Validator.new(method).validate
    errors.count("unbound variable: missing").should eq(1)
  end

  it "accepts phi bindings" do
    int = Tartan::IR::Type::IntTy.new
    phi = Tartan::IR::Phi.new("x", [
      Tartan::IR::Literal.new(1),
      Tartan::IR::Literal.new("fallback"),
    ])
    body = Tartan::IR::Branch.new(
      Tartan::IR::Predicate::IsNil,
      phi,
      Tartan::IR::Return.new(Tartan::IR::Var.new("x", int)),
      Tartan::IR::Return.new(Tartan::IR::Literal.new(nil)),
    )
    method = Tartan::IR::Method.new("sample", [] of Tartan::IR::Parameter, int, body)

    Tartan::IR::Validator.new(method).validate.should be_empty
  end

  it "includes all findings in the validation error" do
    int = Tartan::IR::Type::IntTy.new
    method = Tartan::IR::Method.new(
      "",
      [Tartan::IR::Parameter.new("", int)],
      int,
      Tartan::IR::Return.new(Tartan::IR::Var.new("missing", int)),
    )
    message = ""
    begin
      Tartan::IR::Validator.new(method).validate!
    rescue error : Tartan::IR::Validator::ValidationError
      message = error.message.to_s
    end

    message.should contain("method name must not be empty")
    message.should contain("parameter name must not be empty")
    message.should contain("unbound variable: missing")
  end
end
