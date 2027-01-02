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
      # A call to a same-file method whose own return position returns nil on
      # some path; the name is that method and `method` its canonical symbol.
      Helper
    end

    private struct NilSource
      getter origin : NilOrigin
      getter name : String
      getter method : String?

      def initialize(@origin : NilOrigin, @name : String = "", @method : String? = nil)
      end
    end

    # Same-file methods whose body returns nil on at least one path, keyed by
    # `owner#name` / `owner.name`.  Built once per audit and consulted when a
    # call to a helper is the return position.
    private alias HelperIndex = Hash(String, Array(NilSource))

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
      helpers = helper_index(methods)
      findings = [] of Finding
      skipped = [] of Skipped
      methods.each { |method| audit_method(method, helpers, lake, workspace, timeout, findings, skipped) }
      Report.new(findings, skipped)
    end

    private def audit_method(
      method : IR::Method,
      helpers : HelperIndex,
      lake : String,
      workspace : String,
      timeout : Time::Span,
      findings : Array(Finding),
      skipped : Array(Skipped),
    ) : Nil
      if kind = candidate_kind(method, helpers)
        result = confirm(method, kind, lake, workspace, timeout)
        case result
        when Finding then findings << result
        when Skipped then skipped << result
        when String  then skipped << skipped_for(method, kind, result)
        end
      elsif skip = nil_call_skip(method, helpers)
        skipped << skip
      end
    end

    # Methods that return nil on some path, with their nil sources.  A helper
    # is indexed under its canonical symbol and its bare name so an unqualified
    # same-file call resolves; a method that is not itself a nil producer is
    # left out.  Cycles between helpers terminate through the fixed point below.
    def helper_index(methods : Array(IR::Method)) : HelperIndex
      index = {} of String => Array(NilSource)
      seen = Set(String).new
      loop do
        changed = false
        methods.each do |method|
          key = method.symbol
          next if seen.includes?(key)
          sources = nil_sources(method.body, LocalSources.new, index)
          # A method whose body failed to translate to a known return type still
          # names a helper call; keep the helper in the index so its caller can
          # report the chain rather than lose it to a Top body.
          next if sources.empty? && !helper_call?(method.body)
          index[key] = sources
          index["#{method.name}"] = sources unless index.has_key?("#{method.name}")
          index["#{method.owner}.#{method.name}"] = sources unless index.has_key?("#{method.owner}.#{method.name}")
          seen << key
          changed = true
        end
        break unless changed
      end
      index
    end

    # A body that is a call naming a same-file helper (a Top-typed helper is
    # not yet in the index; a later pass picks it up once the helper's own
    # sources are known).
    private def helper_call?(expr : IR::Expr) : Bool
      expr.is_a?(IR::Call)
    end

    private def helper_sources(call : IR::Call, helpers : HelperIndex) : Array(NilSource)?
      return unless helpers.has_key?(call.callee)
      [NilSource.new(NilOrigin::Helper, call.callee, call.callee)]
    end

    def skipped_for(method : IR::Method, kind : Kind, reason : String) : Skipped
      span = method.span
      Skipped.new(method.symbol, span.try(&.file), span.try(&.start_line), kind, reason)
    end

    # Why the static side thinks this method is worth a proof, or nil.
    def candidate_kind(method : IR::Method, helpers : HelperIndex = HelperIndex.new) : Kind?
      body = method.body.static_type.normalize
      declared = method.return_type.normalize
      return if body.is_a?(IR::Type::Top) || declared.is_a?(IR::Type::Top)
      return if body == declared
      if nil_carrying?(body) && !admits_nil?(declared)
        return if call_only_nil?(method, body, helpers)
        sources = nil_sources(method.body, LocalSources.new, helpers)
        explicit = sources.any? { |source| explicit_origin?(source.origin) || source.origin == NilOrigin::Helper }
        return Kind::NilUnion if nil_union?(body) && explicit
      end
      return Kind::Primitive if IR::Type.refutable?(body, declared)
      return Kind::NominalArity if nominal_arity_mismatch?(body, declared)
      nil
    end

    # A nil body reached only through a call result is a cutoff, not a
    # primitive mismatch: the method itself never returns a nil literal.  A
    # call to a same-file helper that returns nil is a finding, because the
    # helper's own body is part of the project.
    private def call_only_nil?(method : IR::Method, body : IR::Type, helpers : HelperIndex = HelperIndex.new) : Bool
      return false unless body.is_a?(IR::Type::NilTy)
      sources = nil_sources(method.body, LocalSources.new, helpers)
      !sources.any? { |source| explicit_origin?(source.origin) || source.origin == NilOrigin::Helper } &&
        sources.any? { |source| call_origin?(source.origin) }
    end

    private def explicit_origin?(origin : NilOrigin) : Bool
      origin == NilOrigin::Literal || origin == NilOrigin::Variable
    end

    # A method whose body reaches nil through a call result (its declared
    # return type carries nil, or its type is unknown) is a cutoff with a
    # reason, never a finding: the method itself never returns a nil literal,
    # and the union is as strong as the callee's signature or as weak as a
    # missing one.  A body that is `Top` stays silent unless the return
    # position reaches a call or nil the walk can name, so a method whose
    # inference degraded elsewhere is not listed.
    def nil_call_skip(method : IR::Method, helpers : HelperIndex = HelperIndex.new) : Skipped?
      declared = method.return_type.normalize
      return if declared.is_a?(IR::Type::Top) || admits_nil?(declared)
      body = method.body.static_type.normalize
      return if body == declared
      return unless body.is_a?(IR::Type::Top) || nil_carrying?(body)
      sources = nil_sources(method.body, LocalSources.new, helpers)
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
      in NilOrigin::Helper      then "the body returns a call to a same-file helper that may return nil (#{source.name}); witness #{nil_witness(declared)}"
      end
    end

    private def nil_witness(declared : IR::Type) : String
      "nil : Tartan.Ty.nilTy is not a #{declared.to_lean}"
    end

    private alias LocalSources = Hash(String, Array(NilSource))

    # Every nil-related leaf the return position can reach.  Local assignments
    # are tracked so a nil handed through a local chain keeps the origin of
    # the value that produced it, and a reassignment replaces the earlier
    # binding.  A truthy `||` branch whose then arm is the subject itself
    # never returns nil (that is what truthy means), so the walk takes only the
    # else arm there.
    private def nil_sources(expr : IR::Expr, locals : LocalSources = LocalSources.new, helpers : HelperIndex = HelperIndex.new) : Array(NilSource)
      case expr
      when IR::Literal then literal_sources(expr)
      when IR::Var     then var_sources(expr, locals)
      when IR::Call    then helper_sources(expr, helpers) || call_sources(expr)
      when IR::Return  then nil_sources(expr.value, locals, helpers)
      when IR::Seq     then sequence_sources(expr, locals, helpers)
      when IR::Branch  then branch_sources(expr, locals, helpers)
      when IR::Rescue  then rescue_sources(expr, locals, helpers)
      when IR::Phi     then phi_sources(expr, locals, helpers)
      when IR::Assign
        sources = nil_sources(expr.value, locals, helpers)
        locals[expr.name] = sources
        sources
      when IR::IvarWrite, IR::GlobalWrite then nil_sources(expr.value, locals, helpers)
      else                                     [] of NilSource
      end
    end

    private def literal_sources(expr : IR::Literal) : Array(NilSource)
      expr.value.nil? ? [NilSource.new(NilOrigin::Literal)] : [] of NilSource
    end

    private def var_sources(expr : IR::Var, locals : LocalSources) : Array(NilSource)
      if tracked = locals[expr.name]?
        return tracked
      end
      nil_carrying?(expr.static_type.normalize) ? [NilSource.new(NilOrigin::Variable, expr.name)] : [] of NilSource
    end

    private def sequence_sources(expr : IR::Seq, locals : LocalSources, helpers : HelperIndex = HelperIndex.new) : Array(NilSource)
      expr.exprs[0, expr.exprs.size - 1].each { |statement| apply_statement(statement, locals, helpers) }
      nil_sources(expr.exprs.last, locals, helpers)
    end

    private def phi_sources(expr : IR::Phi, locals : LocalSources, helpers : HelperIndex = HelperIndex.new) : Array(NilSource)
      expr.incoming.flat_map { |incoming| nil_sources(incoming, locals.dup, helpers) }
    end

    private def rescue_sources(expr : IR::Rescue, locals : LocalSources, helpers : HelperIndex = HelperIndex.new) : Array(NilSource)
      nil_sources(expr.body, locals.dup, helpers) + nil_sources(expr.rescue_body, locals.dup, helpers)
    end

    private def call_sources(call : IR::Call) : Array(NilSource)
      type = call.return_type.normalize
      if type.is_a?(IR::Type::Top)
        [NilSource.new(NilOrigin::UnknownCall, call.callee)]
      elsif nil_carrying?(type)
        [NilSource.new(NilOrigin::Call, call.callee)]
      else
        [] of NilSource
      end
    end

    # An `||` lowers to a truthy branch that returns its own subject; that
    # arm never yields nil.  A ternary with a comparable pair is also a
    # truthy branch whose then arm is a literal (or a call), and it is not
    # this shape, so both arms count.  The subject is compared by shape, not
    # span: the duplicated IR node is a separate copy.
    private def branch_sources(branch : IR::Branch, locals : LocalSources, helpers : HelperIndex = HelperIndex.new) : Array(NilSource)
      if branch.predicate == IR::Predicate::Truthy && same_expression?(branch.subject, branch.then_branch)
        return nil_sources(branch.else_branch, locals.dup, helpers)
      end
      unique_sources(nil_sources(branch.then_branch, locals.dup, helpers) + nil_sources(branch.else_branch, locals.dup, helpers))
    end

    # Walks a statement for the bindings it leaves behind.  An arm that does
    # not bind a name the other arm binds leaves the Ruby default nil there,
    # and a loop may run zero times, so both cases merge an implicit nil.
    private def apply_statement(expr : IR::Expr, locals : LocalSources, helpers : HelperIndex = HelperIndex.new) : Nil
      case expr
      when IR::Assign then nil_sources(expr, locals, helpers)
      when IR::Seq    then expr.exprs.each { |statement| apply_statement(statement, locals, helpers) }
      when IR::Branch then apply_branch(expr, locals, helpers)
      when IR::Loop   then apply_loop(expr, locals, helpers)
      when IR::Rescue then apply_rescue(expr, locals, helpers)
      when IR::Return then apply_statement(expr.value, locals, helpers)
      end
      nil
    end

    private def apply_branch(branch : IR::Branch, locals : LocalSources, helpers : HelperIndex = HelperIndex.new) : Nil
      then_locals = locals.dup
      else_locals = locals.dup
      apply_statement(branch.then_branch, then_locals, helpers)
      apply_statement(branch.else_branch, else_locals, helpers)
      merge_locals(locals, then_locals, else_locals)
    end

    private def apply_loop(loop : IR::Loop, locals : LocalSources, helpers : HelperIndex = HelperIndex.new) : Nil
      body_locals = locals.dup
      apply_statement(loop.body, body_locals, helpers)
      merge_locals(locals, locals.dup, body_locals)
    end

    private def apply_rescue(rescue : IR::Rescue, locals : LocalSources, helpers : HelperIndex = HelperIndex.new) : Nil
      body_locals = locals.dup
      rescue_locals = locals.dup
      apply_statement(rescue.body, body_locals, helpers)
      apply_statement(rescue.rescue_body, rescue_locals, helpers)
      merge_locals(locals, body_locals, rescue_locals)
    end

    private def merge_locals(into : LocalSources, left : LocalSources, right : LocalSources) : Nil
      (left.keys | right.keys).each do |name|
        left_sources = left[name]?
        right_sources = right[name]?
        sources = [] of NilSource
        sources.concat(left_sources) if left_sources
        sources.concat(right_sources) if right_sources
        sources << NilSource.new(NilOrigin::Literal) if left_sources.nil? || right_sources.nil?
        into[name] = unique_sources(sources)
      end
    end

    private def unique_sources(sources : Array(NilSource)) : Array(NilSource)
      sources.uniq { |source| {source.origin, source.name} }
    end

    # The `||` lowering duplicates the subject's value into the then arm, so
    # the two IR expressions have the same shape.  The duplicate reuses the
    # subject node or copies it without a span, so a span mismatch on an
    # otherwise identical tree still counts as the same occurrence; an `if`
    # whose test and body are equal in shape is rare and only affects the
    # yield of an arm that returns its test unchanged.
    private def same_expression?(left : IR::Expr, right : IR::Expr) : Bool
      structurally_equal?(left, right)
    end

    private def same_span?(left : IR::SourceSpan, right : IR::SourceSpan) : Bool
      left.file == right.file && left.start_line == right.start_line &&
        left.start_column == right.start_column && left.end_line == right.end_line &&
        left.end_column == right.end_column
    end

    private def structurally_equal?(left : IR::Expr, right : IR::Expr) : Bool
      IR::Serializer.expr_shape(left) == IR::Serializer.expr_shape(right)
    end

    private def call_origin?(origin : NilOrigin) : Bool
      origin == NilOrigin::Call || origin == NilOrigin::UnknownCall
    end

    private def nil_carrying?(type : IR::Type) : Bool
      type.is_a?(IR::Type::NilTy) || nil_union?(type)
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
