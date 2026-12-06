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
end
