require "json"

require "./ir"
require "./premise_digest"

module Tartan
  # Open premises checked against the values a program actually has.
  #
  # A premise is a claim the frontend could not prove: "this constant holds an
  # `Int`", "this call returns a `String`".  Until now it existed only as a
  # hypothesis of the generated theorem, which says what TARTAN believed and
  # nothing about whether the program agrees.  Here the same claim becomes a
  # Ruby assertion and is run, so a belief that is wrong shows up as a
  # counterexample instead of staying an assumption.
  module Premises
    # One premise together with the type behind it.
    #
    # The IR records the proposition, not the type it mentions, and adding a
    # field there would change every method id and certificate ever issued.  The
    # type therefore travels beside the IR, from the frontend that knows it.
    struct Premise
      # The constant as it is written in the source.
      getter name : String
      getter type : IR::Type
      # Enclosing type, so a nested constant can be found at runtime.
      getter owner : String?
      # The method the premise belongs to, `owner#name`.
      getter symbol : String

      def initialize(@name : String, @type : IR::Type, @owner : String?, @symbol : String)
      end

      # The constant as the running program sees it.
      def qualified : String
        owner ? "#{owner}::#{name}" : name
      end

      # Where Ruby would look for the constant, innermost scope first.  A read
      # inside `A::B::C` finds `A::B::C::NAME`, then `A::B::NAME`, then `A::NAME`,
      # then `NAME`, so the check has to try the same scopes in the same order.
      def candidates : Array(String)
        scope = owner
        return [name] unless scope

        parts = scope.split("::")
        found = [] of String
        until parts.empty?
          found << (parts + [name]).join("::")
          parts = parts[0, parts.size - 1]
        end
        found << name
      end

      def type_name : String
        type.normalize.to_lean
      end
    end

    # What checking a premise found.
    enum Outcome
      # The value has the assumed type, so the premise describes the program.
      Held
      # The value does not have the assumed type: the premise is false.
      Violated
      # The constant is not defined after loading the file.  The premise cannot
      # be checked, which is not the same as being false.
      Missing
      # The premise carries no type, so there is nothing to check.
      Untyped
      # Asking the value raised.  The check itself failed, which says nothing
      # about whether the premise is true.
      Error

      def to_token : String
        case self
        in Held     then "held"
        in Violated then "violated"
        in Missing  then "missing"
        in Untyped  then "untyped"
        in Error    then "error"
        end
      end
    end

    struct Check
      getter premise : Premise
      getter outcome : Outcome
      # The class the value actually had, or the error it raised.
      getter actual : String
      # The active Ruby definition behind the premise, when it has one.
      getter provenance : PremiseDigest::Definition?
      # The deterministic runtime value read for the premise, when available.
      getter runtime_reads : String?

      def initialize(
        @premise : Premise,
        @outcome : Outcome,
        @actual : String = "",
        @provenance : PremiseDigest::Definition? = nil,
        @runtime_reads : String? = nil,
      )
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "name", premise.qualified
          json.field "symbol", premise.symbol
          json.field "type", premise.type_name
          json.field "state", outcome.to_token
          json.field "actual", actual
          if value = runtime_reads
            json.field "runtime_reads", value
          end
          if definition = provenance
            json.field "provenance", definition
          end
        end
      end
    end

    # Turns a premise into a Ruby expression that decides it.
    module Assertions
      extend self

      # Fixed part of every generated program.  `tartan_const` walks the path so
      # a nested constant resolves, and returns a sentinel rather than `nil` so a
      # constant that is legitimately `nil` is not confused with a missing one.
      PREAMBLE = <<-'RUBY'
        require "json"

        TARTAN_MISSING = Object.new

        def tartan_const(path)
          path.split("::").inject(Object) { |scope, name| scope.const_get(name) }
        rescue NameError
          TARTAN_MISSING
        end

        def tartan_is_a?(value, path)
          value.is_a?(tartan_const(path))
        rescue NameError
          false
        end

        def tartan_find(candidates)
          candidates.each do |candidate|
            value = tartan_const(candidate)
            return value unless value.equal?(TARTAN_MISSING)
          end
          TARTAN_MISSING
        end

        def tartan_render(value)
          case value
          when nil, true, false, Numeric, String, Symbol then value.inspect
          when Array then "Array(#{value.size})"
          when Hash then "Hash(#{value.size})"
          else value.class.name
          end
        end

        def tartan_check(results, label, candidates, predicate)
          value = tartan_find(candidates)
          if value.equal?(TARTAN_MISSING)
            results << {name: label, state: "missing", actual: "", value: nil}
          else
            state = predicate.call(value) ? "held" : "violated"
            results << {name: label, state: state, actual: value.class.name, value: tartan_render(value)}
          end
        rescue StandardError => error
          results << {name: label, state: "error", actual: "#{error.class}: #{error.message}", value: nil}
        end

        results = []
        RUBY

      # A program that loads the file and checks every premise that has a type.
      def script(source : String, premises : Array(Premise)) : String
        String.build do |io|
          io << PREAMBLE
          io << "\nrequire " << File.expand_path(source).inspect << "\n\n"
          premises.each do |premise|
            predicate = predicate(premise.type)
            next unless predicate

            io << "tartan_check(results, " << premise.qualified.inspect << ", "
            io << premise.candidates.inspect << ", ->(value) { "
            io << predicate
            io << " })\n"
          end
          io << "\nputs JSON.generate(results)\n"
        end
      end

      # The Ruby test for one type, or nil when the type says nothing.
      def predicate(type : IR::Type) : String?
        case type = type.normalize
        when IR::Type::Union        then any_of(type.members)
        when IR::Type::Intersection then all_of(type.members)
        else                             scalar(type)
        end
      end

      private def scalar(type : IR::Type) : String?
        case type
        when IR::Type::Top      then nil
        when IR::Type::Bot      then "false"
        when IR::Type::NilTy    then "value.nil?"
        when IR::Type::BoolTy   then "(value == true || value == false)"
        when IR::Type::IntTy    then "value.is_a?(Integer)"
        when IR::Type::FloatTy  then "value.is_a?(Float)"
        when IR::Type::StringTy then "value.is_a?(String)"
        when IR::Type::SymbolTy then "value.is_a?(Symbol)"
        when IR::Type::Tuple    then "value.is_a?(Array)"
        when IR::Type::Proc     then "value.is_a?(Proc)"
        when IR::Type::Nominal  then nominal(type)
        end
      end

      # A parameterised collection is checked through its elements, so an
      # `Array(Int)` that holds a string is a violation rather than a type that
      # only matches the container.
      private def nominal(type : IR::Type::Nominal) : String
        guard = %(tartan_is_a?(value, #{type.name.inspect}))
        return guard unless type.name == "Array" || type.name == "Hash"
        element = type.args.first?
        return guard unless element
        test = element_predicate(element)
        return guard unless test
        part = type.name == "Hash" ? "value.values" : "value"
        %(#{guard} && #{part}.all? { |item| #{test} })
      end

      # The element is checked against `item`, so the expression is generated
      # against that name rather than against `value`.
      private def element_predicate(type : IR::Type) : String?
        test = predicate(type)
        test.try(&.gsub("value", "item"))
      end

      private def any_of(members : Array(IR::Type)) : String?
        parts = members.compact_map { |member| predicate(member) }
        # A union that contains `Top` accepts anything, so it says nothing.
        return if parts.size != members.size || parts.empty?

        "(#{parts.join(" || ")})"
      end

      private def all_of(members : Array(IR::Type)) : String?
        parts = members.compact_map { |member| predicate(member) }
        return if parts.size != members.size || parts.empty?

        "(#{parts.join(" && ")})"
      end
    end

    # Runs the generated program and reads its verdicts back.
    module Runner
      extend self

      # One answer from the generated program.
      private struct Answer
        include JSON::Serializable

        getter name : String
        getter state : String
        getter actual : String
        getter value : String?
      end

      DEFAULT_TIMEOUT = 60.seconds

      record Report,
        checks : Array(Check),
        output : String,
        error : String,
        status : Int32 do
        def violated : Array(Check)
          checks.select(&.outcome.violated?)
        end
      end

      def check(source : String, premises : Array(Premise), ruby : String, timeout : Time::Span? = DEFAULT_TIMEOUT) : Report
        script = Assertions.script(source, premises)
        File.tempfile("tartan-premises", ".rb") do |file|
          file.print(script)
          file.flush
          return run(file.path, source, premises, ruby, timeout)
        end
        raise IO::Error.new("could not write a temporary Ruby program")
      end

      private def premise_digest(source : String) : Array(PremiseDigest::Definition)
        return [] of PremiseDigest::Definition unless File.file?(source)

        PremiseDigest.definitions(File.read(source), source)
      rescue
        [] of PremiseDigest::Definition
      end

      private def run(script : String, source : String, premises : Array(Premise), ruby : String, timeout : Time::Span?) : Report
        stdout_path = File.tempname("tartan-premises-out")
        stderr_path = File.tempname("tartan-premises-err")
        status = capture(ruby, script, stdout_path, stderr_path, timeout)
        output = take(stdout_path)
        error = take(stderr_path)
        found = parse(output)
        definitions = premise_digest(source)
        checks = premises.map do |premise|
          result = found[premise.qualified]?
          provenance = definitions.find { |definition| definition.symbol == premise.symbol }
          if result
            Check.new(premise, result[0], result[1], provenance, result[2])
          else
            Check.new(premise, Outcome::Untyped, provenance: provenance)
          end
        end
        Report.new(checks, output, error, exit_code(status))
      end

      # Output goes to files rather than pipes.  A pipe stays open as long as any
      # process holds it, so a program that starts a child would keep the reader
      # waiting even after the deadline passed.
      private def capture(
        ruby : String,
        script : String,
        stdout_path : String,
        stderr_path : String,
        timeout : Time::Span?,
      ) : Process::Status
        stdout_io = File.open(stdout_path, "w")
        stderr_io = File.open(stderr_path, "w")
        begin
          wait(Process.new(ruby, [script], output: stdout_io, error: stderr_io), timeout)
        ensure
          stdout_io.close
          stderr_io.close
        end
      end

      private def take(path : String) : String
        File.exists?(path) ? File.read(path) : ""
      ensure
        File.delete?(path)
      end

      private def wait(process : Process, timeout : Time::Span?) : Process::Status
        return process.wait unless timeout
        channel = Channel(Process::Status).new(1)
        spawn { channel.send(process.wait) }
        select
        when status = channel.receive
          status
        when timeout(timeout)
          # The waiter fiber is already inside `wait`, so this one must not call
          # it again: it would block forever on a process the other one reaps.
          process.signal(Signal::KILL)
          channel.receive
        end
      end

      private def exit_code(status : Process::Status) : Int32
        # A process killed by a signal has no exit code, so report it the way a
        # shell does.
        status.exit_code? || 128 + status.system_exit_status.to_i32
      end

      # The program prints one line of JSON; anything the checked file printed
      # itself comes before it.
      private def parse(output : String) : Hash(String, Tuple(Outcome, String, String?))
        line = output.lines.reverse!.find(&.starts_with?("["))
        found = {} of String => Tuple(Outcome, String, String?)
        return found unless line

        Array(Answer).from_json(line).each do |answer|
          found[answer.name] = {outcome(answer.state), answer.actual, answer.value}
        end
        found
      rescue JSON::ParseException
        {} of String => Tuple(Outcome, String, String?)
      end

      private def outcome(token : String) : Outcome
        case token
        when "held"     then Outcome::Held
        when "violated" then Outcome::Violated
        when "missing"  then Outcome::Missing
        when "error"    then Outcome::Error
        else                 Outcome::Untyped
        end
      end
    end
  end
end
