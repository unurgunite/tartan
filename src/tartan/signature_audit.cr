require "json"
require "./ir"
require "./contracts"
require "./diagnostics"
require "./backends/lean4/emitter"

module Tartan
  # Audits declared signatures against what the body actually returns.
  #
  # The first question a project asks is "where do my declared types lie?".  A
  # coverage report answers it only after proving every method, and the answer
  # is buried in a `refuted` count.  This module narrows the search to methods
  # whose declared return type is visibly narrower than the body: a union that
  # carries `nil` where the declaration does not admit it, a different
  # primitive, or the same nominal with a different number of type arguments.
  #
  # A candidate is not a finding until Lean rejects its obligation.  The static
  # check only decides where to spend a proof; the emitted module is the
  # evidence, and a candidate Lean accepts stays a cutoff instead of becoming a
  # claim about the code.
  module SignatureAudit
    extend self

    SCHEMA_VERSION = 1
    FORMATS        = %w[text json]

    # Why a method was picked as a candidate.
    enum Kind
      NilUnion
      Primitive
      NominalArity

      def to_token : String
        case self
        in NilUnion     then "nil_union"
        in Primitive    then "primitive"
        in NominalArity then "nominal_arity"
        end
      end
    end

    # A candidate Lean rejected: the obligation has no proof and the body type
    # says what the declaration does not admit.
    struct Finding
      getter symbol : String
      getter file : String?
      getter line : Int32?
      getter column : Int32?
      getter kind : Kind
      getter declared : String
      getter body : String
      getter witness : String?

      def initialize(
        @symbol : String,
        @file : String?,
        @line : Int32?,
        @column : Int32?,
        @kind : Kind,
        @declared : String,
        @body : String,
        @witness : String?,
      )
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "symbol", @symbol
          json.field "file", @file
          json.field "line", @line
          json.field "column", @column
          json.field "kind", @kind.to_token
          json.field "declared", @declared
          json.field "body", @body
          json.field "witness", @witness
        end
      end
    end

    # A candidate Lean did not reject, or a method the toolchain could not check.
    struct Skipped
      getter symbol : String
      getter file : String?
      getter line : Int32?
      getter kind : Kind
      getter reason : String

      def initialize(
        @symbol : String,
        @file : String?,
        @line : Int32?,
        @kind : Kind,
        @reason : String,
      )
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "symbol", @symbol
          json.field "file", @file
          json.field "line", @line
          json.field "kind", @kind.to_token
          json.field "reason", @reason
        end
      end
    end

    struct Report
      getter findings : Array(Finding)
      getter skipped : Array(Skipped)

      def initialize(@findings : Array(Finding), @skipped : Array(Skipped))
      end

      def exit_code : Int32
        @findings.empty? ? 0 : 1
      end

      def to_json : String
        JSON.build do |json|
          json.object do
            json.field "schema_version", SCHEMA_VERSION
            json.field "findings" do
              json.array { @findings.each(&.to_json(json)) }
            end
            json.field "skipped" do
              json.array { @skipped.each(&.to_json(json)) }
            end
          end
        end
      end

      def to_text : String
        String.build do |io|
          @findings.each do |finding|
            io << finding.symbol << ": declared " << finding.declared
            io << ", body " << finding.body
            io << ", witness " << (finding.witness || "none") << '\n'
          end
          @skipped.each do |skipped|
            io << skipped.symbol << ": skipped (" << skipped.kind.to_token << ") " << skipped.reason << '\n'
          end
        end
      end
    end

    # Runs the audit over translated methods.  `lake` is required: a candidate
    # is only reported once the emitted obligation was compiled and rejected.
    def audit(
      methods : Array(IR::Method),
      lake : String,
      workspace : String = Diagnostics::Verifier.project_dir,
      timeout : Time::Span = 120.seconds,
    ) : Report
      findings = [] of Finding
      skipped = [] of Skipped
      methods.each do |method|
        next unless kind = candidate_kind(method)
        result = confirm(method, kind, lake, workspace, timeout)
        case result
        when Finding then findings << result
        when Skipped then skipped << result
        when String  then skipped << skipped_for(method, kind, result)
        end
      end
      Report.new(findings, skipped)
    end

    def skipped_for(method : IR::Method, kind : Kind, reason : String) : Skipped
      span = method.span
      Skipped.new(method.symbol, span.try(&.file), span.try(&.start_line), kind, reason)
    end

    # Why the static side thinks this method is worth a proof, or nil.
    def candidate_kind(method : IR::Method) : Kind?
      body = method.body.static_type.normalize
      declared = method.return_type.normalize
      return if body.is_a?(IR::Type::Top) || declared.is_a?(IR::Type::Top)
      return if body == declared
      return Kind::NilUnion if nil_union?(body) && !admits_nil?(declared) && returns_nil_literal?(method.body)
      return Kind::Primitive if IR::Type.refutable?(body, declared)
      return Kind::NominalArity if nominal_arity_mismatch?(body, declared)
      nil
    end

    # A `nil` member of an inferred union only says the body can return nil
    # when a nil literal is what the method actually returns on some path.
    # When nil enters through a call result or an unmodelled `||`, the union is
    # an inference approximation, not a path the method takes, so it is not a
    # candidate.
    private def returns_nil_literal?(expr : IR::Expr) : Bool
      case expr
      when IR::Literal then expr.value.nil?
      when IR::Return  then returns_nil_literal?(expr.value)
      when IR::Seq     then !expr.exprs.empty? && returns_nil_literal?(expr.exprs.last)
      when IR::Branch  then returns_nil_literal?(expr.then_branch) || returns_nil_literal?(expr.else_branch)
      when IR::Rescue  then returns_nil_literal?(expr.body) || returns_nil_literal?(expr.rescue_body)
      when IR::Phi     then expr.incoming.any? { |incoming| returns_nil_literal?(incoming) }
      when IR::Assign, IR::IvarWrite, IR::GlobalWrite
        returns_nil_literal?(expr.value)
      else
        false
      end
    end

    private def nil_union?(type : IR::Type) : Bool
      type.is_a?(IR::Type::Union) && type.members.any?(IR::Type::NilTy)
    end

    private def admits_nil?(type : IR::Type) : Bool
      case type
      when IR::Type::NilTy then true
      when IR::Type::Union then type.members.any? { |member| admits_nil?(member) }
      else                      false
      end
    end

    # The same nominal with a different number of type arguments.  A side with
    # no arguments is an unknown collection rather than a mismatch, so it is
    # left alone: proving `Hash` below `Hash[Symbol, Object]` says nothing the
    # caller did not already assume.
    private def nominal_arity_mismatch?(body : IR::Type, declared : IR::Type) : Bool
      return false unless body.is_a?(IR::Type::Nominal) && declared.is_a?(IR::Type::Nominal)
      return false unless body.name == declared.name
      return false if body.args.empty? || declared.args.empty?
      body.args.size != declared.args.size
    end

    # Runs Lean on the method's own module when the emitter can write one, and
    # on a deliberately unproved statement when it cannot.  Lean accepting the
    # module means the obligation held (or the toolchain disagreed with the
    # static check), so the candidate is never reported as a finding.
    private def confirm(
      method : IR::Method,
      kind : Kind,
      lake : String,
      workspace : String,
      timeout : Time::Span,
    ) : Finding | Skipped | String
      emitter = Backends::Lean4::Emitter.new
      module_text =
        begin
          emitter.emit(method)
        rescue Backends::Lean4::Emitter::UnsupportedSubtyping
          emitter.emit_refutation(method)
        end
      result = run_lean(module_text, lake, workspace, timeout)
      return "the obligation was accepted by Lean" if result.success?
      finding_for(method, kind)
    end

    private def run_lean(text : String, lake : String, workspace : String, timeout : Time::Span) : Diagnostics::LeanResult
      File.tempfile("tartan-signature-audit", ".lean") do |file|
        file.print text
        file.flush
        return Diagnostics::LeanRunner.run(lake, file.path, workspace, timeout)
      end
      raise IO::Error.new("could not write a temporary Lean module")
    end

    private def finding_for(method : IR::Method, kind : Kind) : Finding
      span = method.span
      Finding.new(
        method.symbol,
        span.try(&.file),
        span.try(&.start_line),
        span.try(&.start_column),
        kind,
        method.return_type.normalize.to_lean,
        method.body.static_type.normalize.to_lean,
        witness_for(method),
      )
    end

    # A representative value of the inferred type that cannot be the declared
    # one.  For a primitive mismatch the existing witness says it; for a union
    # that carries `nil` the witness is the nil member.
    private def witness_for(method : IR::Method) : String?
      body = method.body.static_type.normalize
      declared = method.return_type.normalize
      if witness = Diagnostics::Witness.describe(method)
        return witness
      end
      if body.is_a?(IR::Type::Union)
        member = body.members.find(&.is_a?(IR::Type::NilTy))
        return "nil : Tartan.Ty.nilTy is not a #{declared.to_lean}" if member
      end
      nil
    end
  end
end
