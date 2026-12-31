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

    # Where a `nil` in the inferred body type comes from.  An explicit nil is
    # evidence the declaration lies; a nilable call result or an unknown call
    # is only a reason the body type says nothing the declaration already rules
    # out.
    private enum NilOrigin
      Literal
      Variable
      Call
      UnknownCall
    end

    private struct NilSource
      getter origin : NilOrigin
      getter name : String

      def initialize(@origin : NilOrigin, @name : String = "")
      end
    end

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
        if kind = candidate_kind(method)
          result = confirm(method, kind, lake, workspace, timeout)
          case result
          when Finding then findings << result
          when Skipped then skipped << result
          when String  then skipped << skipped_for(method, kind, result)
          end
        elsif skip = nil_call_skip(method)
          skipped << skip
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
      if nil_union?(body) && !admits_nil?(declared)
        explicit = nil_sources(method.body).any? do |source|
          source.origin == NilOrigin::Literal || source.origin == NilOrigin::Variable
        end
        return Kind::NilUnion if explicit
      end
      return Kind::Primitive if IR::Type.refutable?(body, declared)
      return Kind::NominalArity if nominal_arity_mismatch?(body, declared)
      nil
    end

    # A method whose body only reaches nil through a call result (its declared
    # return type carries nil, or its type is unknown) is a cutoff with a
    # reason, never a finding: the method itself never returns a nil literal,
    # and the union is as strong as the callee's signature or as weak as a
    # missing one.
    def nil_call_skip(method : IR::Method) : Skipped?
      declared = method.return_type.normalize
      return if declared.is_a?(IR::Type::Top) || admits_nil?(declared)
      body = method.body.static_type.normalize
      return if body == declared
      sources = nil_sources(method.body)
      # A body whose type is Top only says the inference gave up.  It is worth
      # a cutoff when the return position also reaches a concrete nil, but an
      # unknown call alone is not evidence that the method returns nil.
      if body.is_a?(IR::Type::Top)
        concrete = sources.any? do |source|
          source.origin == NilOrigin::Literal || source.origin == NilOrigin::Variable
        end
        return unless concrete
      elsif !nil_union?(body)
        return
      end
      return if sources.empty?
      reasons = sources.map { |source| nil_source_reason(source, declared) }
      reasons.uniq!
      span = method.span
      Skipped.new(method.symbol, span.try(&.file), span.try(&.start_line), Kind::NilUnion, reasons.join("; "))
    end

    private def nil_source_reason(source : NilSource, declared : IR::Type) : String
      case source.origin
      in NilOrigin::Literal     then "the body returns nil on one path"
      in NilOrigin::Variable    then "the body returns a variable that may be nil (#{source.name}); witness #{nil_witness(declared)}"
      in NilOrigin::Call        then "the body returns a call that may return nil (#{source.name}); witness #{nil_witness(declared)}"
      in NilOrigin::UnknownCall then "the body returns a call with unknown return type (#{source.name})"
      end
    end

    private def nil_witness(declared : IR::Type) : String
      "nil : Tartan.Ty.nilTy is not a #{declared.to_lean}"
    end

    # Every nil-related leaf the return position can reach.  A truthy `||`
    # branch whose then arm is the subject itself never returns nil (that is
    # what truthy means), so the walk takes only the else arm there.
    private def nil_sources(expr : IR::Expr) : Array(NilSource)
      case expr
      when IR::Literal                                then literal_sources(expr)
      when IR::Var                                    then var_sources(expr)
      when IR::Call                                   then call_sources(expr)
      when IR::Return                                 then nil_sources(expr.value)
      when IR::Seq                                    then sequence_sources(expr)
      when IR::Branch                                 then branch_sources(expr)
      when IR::Rescue                                 then nil_sources(expr.body) + nil_sources(expr.rescue_body)
      when IR::Phi                                    then phi_sources(expr)
      when IR::Assign, IR::IvarWrite, IR::GlobalWrite then nil_sources(expr.value)
      else                                                 [] of NilSource
      end
    end

    private def literal_sources(expr : IR::Literal) : Array(NilSource)
      expr.value.nil? ? [NilSource.new(NilOrigin::Literal)] : [] of NilSource
    end

    private def var_sources(expr : IR::Var) : Array(NilSource)
      nil_union?(expr.static_type.normalize) ? [NilSource.new(NilOrigin::Variable, expr.name)] : [] of NilSource
    end

    private def sequence_sources(expr : IR::Seq) : Array(NilSource)
      expr.exprs.empty? ? [] of NilSource : nil_sources(expr.exprs.last)
    end

    private def phi_sources(expr : IR::Phi) : Array(NilSource)
      expr.incoming.flat_map { |incoming| nil_sources(incoming) }
    end

    private def call_sources(call : IR::Call) : Array(NilSource)
      type = call.return_type.normalize
      if type.is_a?(IR::Type::Top)
        [NilSource.new(NilOrigin::UnknownCall, call.callee)]
      elsif nil_union?(type)
        [NilSource.new(NilOrigin::Call, call.callee)]
      else
        [] of NilSource
      end
    end

    private def branch_sources(branch : IR::Branch) : Array(NilSource)
      if branch.predicate == IR::Predicate::Truthy && same_expression?(branch.subject, branch.then_branch)
        return nil_sources(branch.else_branch)
      end
      nil_sources(branch.then_branch) + nil_sources(branch.else_branch)
    end

    # The `||` lowering duplicates the subject into the then arm, so both
    # copies carry the same span.  Hand-built trees have no span, so fall back
    # to a structural name.
    private def same_expression?(left : IR::Expr, right : IR::Expr) : Bool
      return false unless left.class == right.class
      if (left_span = left.span) && (right_span = right.span)
        return same_span?(left_span, right_span)
      end
      name = expression_name(left)
      !name.empty? && name == expression_name(right)
    end

    private def same_span?(left : IR::SourceSpan, right : IR::SourceSpan) : Bool
      left.file == right.file && left.start_line == right.start_line &&
        left.start_column == right.start_column && left.end_line == right.end_line &&
        left.end_column == right.end_column
    end

    private def expression_name(expr : IR::Expr) : String
      case expr
      when IR::Var     then "var:#{expr.name}"
      when IR::Call    then "call:#{expr.callee}/#{expr.args.size}"
      when IR::Literal then "literal:#{expr.value.inspect}"
      else                  ""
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
