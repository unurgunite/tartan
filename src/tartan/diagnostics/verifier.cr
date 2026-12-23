require "../ir"
require "./diagnostic"
require "./lean_output"
require "./lean_runner"
require "./reporter"
require "./witness"
require "../backends/lean4/emitter"
require "./report"
require "./assumption"
require "../cache"
require "../limits"
require "../contracts"

module Tartan
  module Diagnostics
    # Proves one IR method by emitting Lean, compiling it and parsing the
    # result.  The CLI and the corpus runner share this so both see the same
    # verdict for the same method.
    module Verifier
      extend self

      # A report together with the raw compiler result, for callers that need
      # more than the verdict (the certificate bundle records axioms).
      struct Outcome
        getter report : Report
        getter result : LeanResult

        def initialize(@report : Report, @result : LeanResult)
        end
      end

      # Emits the method, runs `lake env lean`, and returns the report.
      def verify(
        method : IR::Method,
        lake : String,
        workspace : String = project_dir,
        lean : String? = nil,
        timeout : Time::Span? = nil,
      ) : Report
        verify_detailed(method, lake, workspace, lean, timeout: timeout).report.with_assumptions(assumptions_for(method))
      end

      # Premises a verdict rests on: declared parameter types, open hypotheses,
      # bundled contracts and types inferred from ivars or constants in the file.
      def assumptions_for(method : IR::Method) : Array(Assumption)
        list = [] of Assumption
        method.params.each do |param|
          next if param.type.normalize.is_a?(IR::Type::Top)
          list << Assumption.new("annotation", "#{method.symbol} param #{param.name}")
        end
        method.hypotheses.each do |hypothesis|
          list << Assumption.new("hypothesis", hypothesis.id)
        end
        collect_assumptions(method.body, list)
        list.uniq!(&.reference)
      end

      private def collect_assumptions(expr : IR::Expr, list : Array(Assumption)) : Nil
        case expr
        when IR::Call
          note_contract(expr, list)
          expr.args.each { |arg| collect_assumptions(arg, list) }
        when IR::ConstantRead
          list << Assumption.new("inference", "constant #{expr.name}")
        when IR::IvarRead
          list << Assumption.new("inference", "ivar #{expr.name}")
        when IR::IvarWrite
          list << Assumption.new("inference", "ivar #{expr.name}")
          collect_assumptions(expr.value, list)
        else
          each_child(expr) { |child| collect_assumptions(child, list) }
        end
      end

      private def each_child(expr : IR::Expr, &block : IR::Expr ->) : Nil
        case expr
        when IR::Assign then block.call(expr.value)
        when IR::Branch
          block.call(expr.subject)
          block.call(expr.then_branch)
          block.call(expr.else_branch)
        when IR::Return      then block.call(expr.value)
        when IR::Seq         then expr.exprs.each { |item| block.call(item) }
        when IR::Phi         then expr.incoming.each { |item| block.call(item) }
        when IR::EqLiteral   then block.call(expr.subject)
        when IR::RespondsTo  then block.call(expr.subject)
        when IR::GlobalWrite then block.call(expr.value)
        end
      end

      private def note_contract(call : IR::Call, list : Array(Assumption)) : Nil
        separator = call.callee.index('#') || call.callee.index('.')
        return unless separator && separator > 0
        receiver = call.callee[0, separator]
        method = call.callee[(separator + 1)..]
        arity = call.args.size
        [Contracts.default, Contracts.ruby].each do |registry|
          registry.entries.each do |entry|
            next unless entry.method == method && entry.arity == arity
            next unless entry.receiver == receiver || receiver.starts_with?(entry.receiver)
            list << Assumption.new("contract", "#{registry.namespace} #{entry.receiver}##{entry.method}/#{entry.arity}")
            return
          end
        end
      end

      # A goal of `Top` is satisfied by every type, so a proof of it says
      # nothing about the method.  Counting it as proven would inflate every
      # coverage number, so it is a cutoff and Lean is not started at all.
      def vacuous?(method : IR::Method) : Bool
        method.return_type.normalize.is_a?(IR::Type::Top)
      end

      # A premise that restates the goal proves nothing about the call it names:
      # the assumed type was copied from the caller's own promise, so the theorem
      # reads "if this call returns what I promised, then I return it".  A method
      # whose premises are all like that holds only on a claim about its goal.
      def tautological?(method : IR::Method) : Bool
        hypotheses = method.hypotheses
        return false if hypotheses.empty?
        goals = [method.return_type.to_lean, method.return_type.normalize.to_lean]
        hypotheses.all? { |hypothesis| tautological_premise?(hypothesis, goals) }
      end

      # True when the premise is a `CallTyping` that repeats one of `goals` and
      # no contract backs it.  A contract-backed premise carries its parameter
      # list in the contract text, which is what tells the two apart.
      private def tautological_premise?(hypothesis : IR::Hypothesis, goals : Array(String)) : Bool
        proposition = hypothesis.lean_prop
        return false unless proposition.starts_with?("Tartan.CallTyping")
        return false if hypothesis.contract.starts_with?("#{hypothesis.symbol}(")
        goals.any? { |goal| proposition.ends_with?("(#{goal})") }
      end

      # The same run, with the compiler output kept.  `probe` is appended after
      # the module, which is how the certificate learns the axiom list.
      def verify_detailed(
        method : IR::Method,
        lake : String,
        workspace : String = project_dir,
        lean : String? = nil,
        probe : String = "",
        timeout : Time::Span? = nil,
      ) : Outcome
        if oversized = oversized_ir_outcome(method)
          return oversized
        end
        settled = settled_outcome(method)
        return settled if settled
        # A probe asks Lean a question the cache cannot answer (the axiom list),
        # so a run that carries one always compiles.
        cache_key = Cache.key(method, workspace, lake) if probe.empty? && Cache.enabled?
        cached = Cache.fetch(cache_key) if cache_key
        return Outcome.new(cached, LeanResult.new("", "cached", true, 0)) if cached
        unless lean_project?(workspace)
          message = missing_project_message(workspace)
          return Outcome.new(missing_project_report(method, message), LeanResult.new("", message, false, 2))
        end
        compile(method, lake, workspace, lean, probe, timeout, cache_key)
      end

      private def compile(
        method : IR::Method,
        lake : String,
        workspace : String,
        lean : String?,
        probe : String,
        timeout : Time::Span?,
        cache_key : String?,
      ) : Outcome
        lean ||= Backends::Lean4::Emitter.new.emit(method)
        if oversized = oversized_proof_outcome(method, lean, probe)
          return oversized
        end
        compile_module(method, lake, workspace, lean, probe, timeout, cache_key)
      end

      private def compile_module(
        method : IR::Method,
        lake : String,
        workspace : String,
        lean : String,
        probe : String,
        timeout : Time::Span?,
        cache_key : String?,
      ) : Outcome
        hypotheses = method.hypotheses
        File.tempfile("tartan-verify", ".lean") do |file|
          file.print lean
          file.print probe
          file.flush
          result = LeanRunner.run(lake, file.path, workspace, timeout)
          report = report_for(result, method, file.path, hypotheses)
          Cache.store(cache_key, report, workspace) if cache_key
          return Outcome.new(report, result)
        end
        raise IO::Error.new("could not write a temporary Lean module")
      end

      # A Lean project is the directory that holds a `lakefile`, so `lake env
      # lean` has a toolchain and the Tartan library.  Without one the compiler
      # would start a toolchain download in a directory that has no pin.
      private def lean_project?(workspace : String) : Bool
        File.exists?(File.join(workspace, "lakefile.lean")) || File.exists?(File.join(workspace, "lakefile.toml"))
      end

      private def missing_project_message(workspace : String) : String
        "no Lean project in #{workspace}: expected lakefile.lean or lakefile.toml"
      end

      private def missing_project_report(method : IR::Method, message : String) : Report
        span = method.span
        diagnostic = Diagnostic.new(
          "tartan.toolchain_error",
          "error",
          message,
          span.try(&.file),
          span.try(&.start_line),
          span.try(&.start_column),
        )
        Report.new([diagnostic], method.hypotheses)
      end

      # A method that cannot say anything is settled without Lean: either the goal
      # is met by every type, or every premise restates that goal.
      private def settled_outcome(method : IR::Method) : Outcome?
        if vacuous?(method)
          return Outcome.new(vacuous_report(method), LeanResult.new("", "the goal is Top", false, 2))
        end
        return unless tautological?(method)
        Outcome.new(tautological_report(method), LeanResult.new("", "every premise restates the goal", false, 2))
      end

      private def report_for(
        result : LeanResult,
        method : IR::Method,
        path : String,
        hypotheses : Array(IR::Hypothesis),
      ) : Report
        return Report.new([] of Diagnostic, hypotheses) if result.success?
        diagnostics = Reporter.diagnostics_for(result, method, path)
        if IR::Type.refutable?(method.body.static_type, method.return_type)
          witness = Witness.describe(method)
          return Report.new(diagnostics.map(&.with_witness(witness)), hypotheses)
        end
        # A module TARTAN believed correct was rejected: the emitter, a premise
        # or the toolchain fell short, which is a limit and not a counterexample.
        Report.new([limitation(diagnostics)] + diagnostics, hypotheses)
      end

      private def vacuous_report(method : IR::Method) : Report
        span = method.span
        diagnostic = Diagnostic.new(
          "tartan.vacuous_goal",
          "error",
          "the goal is Top, so nothing was proved about #{method.symbol}",
          span.try(&.file),
          span.try(&.start_line),
          span.try(&.start_column),
        )
        Report.new([diagnostic], method.hypotheses)
      end

      private def tautological_report(method : IR::Method) : Report
        span = method.span
        diagnostic = Diagnostic.new(
          "tartan.tautological_premises",
          "error",
          "every premise restates the goal, so nothing was proved about #{method.symbol}",
          span.try(&.file),
          span.try(&.start_line),
          span.try(&.start_column),
        )
        Report.new([diagnostic], method.hypotheses)
      end

      private def oversized_ir_outcome(method : IR::Method) : Outcome?
        limit = Limits.max_ir_nodes
        return unless limit
        nodes = IR::Size.method_nodes(method)
        return unless nodes > limit
        message = "IR for #{method.symbol} has #{nodes} nodes, limit is #{limit} (#{Limits::MAX_IR_NODES_ENV})"
        Outcome.new(size_limit_report(method, message), LeanResult.new("", message, false, 2))
      end

      private def oversized_proof_outcome(method : IR::Method, lean : String, probe : String) : Outcome?
        limit = Limits.max_proof_bytes
        return unless limit
        bytes = (lean.bytesize + probe.bytesize).to_i64
        return unless bytes > limit
        message = "emitted Lean module for #{method.symbol} is #{bytes} bytes, limit is #{limit} (#{Limits::MAX_PROOF_BYTES_ENV})"
        Outcome.new(size_limit_report(method, message), LeanResult.new("", message, false, 2))
      end

      private def size_limit_report(method : IR::Method, message : String) : Report
        span = method.span
        diagnostic = Diagnostic.new(
          "tartan.search_limit_exceeded",
          "error",
          message,
          span.try(&.file),
          span.try(&.start_line),
          span.try(&.start_column),
        )
        Report.new([diagnostic], method.hypotheses)
      end

      # The verdict for a rejection of a module that was supposed to hold.
      private def limitation(diagnostics : Array(Diagnostic)) : Diagnostic
        first = diagnostics.first?
        Diagnostic.new(
          "tartan.search_limit_exceeded",
          "error",
          first ? "Lean rejected a module TARTAN expected to hold: #{first.message}" : "Lean rejected a module TARTAN expected to hold",
          first.try(&.file),
          first.try(&.line),
          first.try(&.column),
        )
      end

      # The directory holding the Lean workspace, so `lake env lean` resolves
      # the Tartan library.
      def project_dir : String
        return "." if File.exists?("lakefile.lean") || File.exists?("lakefile.toml")
        return "lean" if File.exists?(File.join("lean", "lakefile.lean"))
        "."
      end
    end
  end
end
