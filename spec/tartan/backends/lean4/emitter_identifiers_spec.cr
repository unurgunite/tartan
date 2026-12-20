require "../../../spec_helper"

private def hostile_method(name : String, params : Array(String), hypothesis : Tartan::IR::Hypothesis? = nil) : Tartan::IR::Method
  int_type = Tartan::IR::Type::IntTy.new
  hypotheses = hypothesis ? [hypothesis] : [] of Tartan::IR::Hypothesis
  Tartan::IR::Method.new(
    name,
    params.map { |param| Tartan::IR::Parameter.new(param, int_type) },
    int_type,
    Tartan::IR::Literal.new(1, int_type),
    hypotheses: hypotheses,
  )
end

private def ident_valid?(ident : String) : Bool
  ident.matches?(/\A[A-Za-z_][A-Za-z0-9_']*\z/) && !Tartan::Backends::Lean4::Emitter::LEAN_KEYWORDS.includes?(ident) && ident != "_"
end

private def emitted_code(lean : String) : String
  lean.split("-/").last
end

private def emitted_idents(lean : String) : Array(String)
  idents = [] of String
  emitted_code(lean).each_line do |line|
    if match = line.match(/\A\s*def (\S+)/)
      idents << match[1]
    elsif match = line.match(/\Atheorem (\S+)/)
      idents << match[1]
    end
  end
  idents
end

private def lean_identifiers_available? : Bool
  !Process.find_executable("lake").nil?
end

describe "Tartan::Backends::Lean4::Emitter identifiers" do
  it "turns a hostile method name and hostile parameters into valid Lean identifiers" do
    injection = "evil\ndef axiom bad : False\n--"
    method = hostile_method(
      injection,
      ["a b", "if", "'quote", "π", "α", "_h1", ""],
      Tartan::IR::Hypothesis.new("crystal", "String#frob", "String", "True"),
    )
    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)

    emitted_idents(lean).each { |ident| ident_valid?(ident).should be_true }
    emitted_code(lean).each_line do |line|
      next unless line.lstrip.starts_with?("def ") || line.lstrip.starts_with?("theorem ")
      ident = (line.lstrip.starts_with?("def ") ? line.lstrip[4..] : line.lstrip[8..]).split.first
      ident_valid?(ident).should be_true
    end
    # A parameter named `_h1` must not collide with the first premise binder.
    lean.should contain("(_h1 : Tartan.Ty)")
    lean.should contain("(__h1 : True)")
  end

  it "cannot close the module header comment from a method name" do
    method = hostile_method("evil -/ axiom bad : False /-", [] of String)
    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)

    header = lean.split("-/").first
    header.should contain("evil - / axiom bad : False / -")
    lean.should_not contain("-/ axiom bad")
  end

  it "keeps parameters that sanitize to the same name apart" do
    method = hostile_method("same", ["α", "β"])
    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)

    binders = lean.each_line.find(&.lstrip.starts_with?("theorem same_sound")) || raise "no theorem line"
    names = binders.scan(/\((\S+) : Tartan\.Ty\)/).map(&.[1])
    names.size.should eq(2)
    names.uniq.size.should eq(2)
    names.each { |name| ident_valid?(name).should be_true }
  end

  it "compiles a module emitted from hostile identifiers" do
    pending!("lake is not on PATH") unless lean_identifiers_available?
    method = hostile_method(
      "do end\n/-- evil -/",
      ["if", "λ"],
      Tartan::IR::Hypothesis.new("crystal", "String#frob", "String", "True"),
    )
    lean = Tartan::Backends::Lean4::Emitter.new.emit(method)
    path = File.join(Dir.tempdir, "tartan-identifiers-#{Process.pid}-#{Random.rand(1_000_000)}.lean")
    File.write(path, lean)

    Tartan::Diagnostics::LeanRunner.run("lake", path, File.join(Dir.current, "lean")).success?.should be_true
  end
end
