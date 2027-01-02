require "digest/sha256"
require "json"
require "process"

require "./low_ir"
require "./cfg"

module Tartan
  module Frontends
    module CrubyC
      # Raised when the Clang driver is missing or its AST cannot be read.
      class ParseError < Exception
      end

      # Parses C with Clang's JSON AST and builds the small LowIR the audit
      # needs: functions, calls, type checks and field accesses with spans.
      # Path facts on every access and check come from a control flow dataflow
      # (see `Cfg`): a guard survives a join only when every incoming path
      # carries it.
      # Splits a compile_commands `command` string into argv, honouring
      # single/double quotes and backslash escapes so paths with spaces work.
      class CommandWords
        getter words = [] of String
        @word = String::Builder.new
        @quote : Char? = nil
        @escaped = false

        def initialize(command : String)
          command.each_char { |char| consume(char) }
          flush
        end

        private def consume(char : Char) : Nil
          if @escaped
            @word << char
            @escaped = false
          elsif @quote.nil? && char == '\\'
            @escaped = true
          elsif @quote.nil? && (char == '"' || char == '\'')
            @quote = char
          elsif char == @quote
            @quote = nil
          elsif @quote.nil? && char.whitespace?
            flush
          else
            @word << char
          end
        end

        private def flush : Nil
          return if @word.empty?

          @words << @word.to_s
          @word = String::Builder.new
        end
      end

      module Parser
        extend self

        # A guard says that `variable` holds a value of `type` ("string" or
        # "array"; any other constant keeps its name) when `positive` holds.
        alias Guard = NamedTuple(name: String, variable: String, type: String, positive: Bool)
        alias SummaryFact = NamedTuple(type: String, positive: Bool)

        # What a helper function guarantees about one parameter. A statement
        # helper has exit facts on the parameter; a predicate helper returns a
        # guard expression. `may_guard` records a guard the helper contains but
        # the dataflow cannot summarise, so callers can report a cutoff instead
        # of silently missing it.
        struct ParameterSummary
          getter index : Int32
          getter statement : Array(SummaryFact)
          getter predicate : SummaryFact?
          getter? may_guard : Bool

          def initialize(@index : Int32, @statement : Array(SummaryFact), @predicate : SummaryFact?, @may_guard : Bool)
          end
        end

        # What a helper function guarantees about its parameters, keyed by
        # parameter position so a call applies each summary to the matching
        # argument.
        struct HelperSummary
          getter parameters : Array(ParameterSummary)

          def initialize(@parameters : Array(ParameterSummary))
          end
        end

        CLANG_ENV   = "TARTAN_CLANG"
        CLANG       = "clang"
        HEADERS_ENV = "TARTAN_RUBY_HEADERS"

        # Pointer width reported by the selected Clang target, in bits.
        def pointer_bits : Int32?
          clang = ENV[CLANG_ENV]? || Process.find_executable(CLANG)
          return unless clang
          output = IO::Memory.new
          error = IO::Memory.new
          status = Process.run(clang, ["-dM", "-E", "-x", "c", "/dev/null"], output: output, error: error)
          return unless status.success?
          output.to_s.each_line do |line|
            if match = line.match(/\A#define __SIZEOF_POINTER__ (\d+)/)
              return match[1].to_i32 * 8
            end
          end
          nil
        end

        def parse(path : String, includes : Array(String) = [] of String, headers : Array(String) = [] of String) : LowFile
          clang = ENV[CLANG_ENV]? || Process.find_executable(CLANG)
          raise ParseError.new("clang not found on PATH (set #{CLANG_ENV})") unless clang
          output = IO::Memory.new
          error = IO::Memory.new
          status = Process.run(clang, arguments(path, includes, headers), output: output, error: error)
          ast = parse_json(output.to_s, path)
          file = builder(path, ast)
          if !status.success? && file.functions.empty?
            raise ParseError.new(clang_failure(error.to_s, path))
          end
          file
        rescue ex : JSON::ParseException
          raise ParseError.new("clang produced invalid AST JSON for #{path}: #{ex.message}")
        end

        private def arguments(path : String, includes : Array(String), headers : Array(String) = [] of String) : Array(String)
          args = ["-Xclang", "-ast-dump=json", "-fsyntax-only"]
          effective_includes(path, includes, headers).each { |dir| args << "-I#{dir}" }
          args << path
          args
        end

        # Include directories for a translation unit: the explicit ones win,
        # then any entry for this file in a compile_commands.json beside it or
        # above it, then pinned Ruby headers (--include-dir or
        # TARTAN_RUBY_HEADERS) or otherwise the Ruby headers of the Ruby
        # running the tool.
        def effective_includes(path : String, includes : Array(String), headers : Array(String) = [] of String) : Array(String)
          dirs = includes.dup
          compile_database_includes(path).each { |dir| dirs << dir unless dirs.includes?(dir) }
          if explicit = explicit_headers(headers)
            explicit.each { |dir| dirs << dir unless dirs.includes?(dir) }
          elsif dirs.empty?
            ruby_header_info(headers)[:dirs].each { |dir| dirs << dir unless dirs.includes?(dir) }
          end
          dirs
        end

        # A pinned set of Ruby header directories: --include-dir values, or
        # TARTAN_RUBY_HEADERS split by the platform path separator.  nil means
        # "ask the Ruby on PATH".
        def explicit_headers(headers : Array(String) = [] of String) : Array(String)?
          list = headers.dup
          if list.empty?
            value = ENV[HEADERS_ENV]?
            return if value.nil? || value.empty?
            list = value.split(':')
          end
          list.map(&.strip).reject(&.empty?).map { |dir| File.expand_path(dir) }
        end

        # The Ruby headers of the Ruby on PATH, with its version so the cache
        # key changes with the Ruby whose headers were read.
        def ruby_header_info(headers : Array(String) = [] of String) : NamedTuple(dirs: Array(String), version: String?)
          if explicit = explicit_headers(headers)
            return {dirs: explicit.select { |dir| Dir.exists?(dir) }, version: nil}
          end
          ruby = Process.find_executable("ruby")
          return {dirs: [] of String, version: nil} unless ruby
          output = IO::Memory.new
          status = Process.run(ruby, ["-rrbconfig", "-e", %q(print RUBY_VERSION, "\n", RbConfig::CONFIG["rubyhdrdir"], "\n", RbConfig::CONFIG["rubyarchhdrdir"])], output: output, error: Process::Redirect::Close)
          lines = output.to_s.lines.map(&.strip)
          return {dirs: [] of String, version: nil} unless status.success?
          return {dirs: [] of String, version: nil} if lines.empty?
          dirs = lines[1..].reject(&.empty?).select { |dir| Dir.exists?(dir) }
          {dirs: dirs, version: lines.first}
        rescue File::Error
          {dirs: [] of String, version: nil}
        end

        # Identity of the headers Clang uses for this file: the directories, the
        # PATH Ruby version when they come from Ruby, and a digest of the header
        # contents.  A changed header set or Ruby version changes the cache key.
        def header_identity(path : String, includes : Array(String), headers : Array(String) = [] of String) : NamedTuple(identity: String, present: Bool)
          explicit = explicit_headers(headers)
          dirs = effective_includes(path, includes, headers).map { |dir| File.expand_path(dir) }
          dirs.uniq!
          info = explicit.nil? && includes.empty? && compile_database_includes(path).empty? ? ruby_header_info(headers) : {dirs: [] of String, version: nil}
          version = info[:version]
          present = !dirs.empty? && dirs.all? { |dir| Dir.exists?(dir) }
          identity = "dirs=#{dirs.join(':')}|ruby=#{version || "explicit"}|headers=#{header_digest(dirs, version)}"
          {identity: identity, present: present}
        end

        def header_digest(dirs : Array(String), version : String? = nil) : String
          digest = Digest::SHA256.new
          digest.update(version.to_s)
          dirs.sort.each do |dir|
            digest.update("dir:#{dir}\0")
            next unless Dir.exists?(dir)
            Dir.glob(File.join(dir, "**", "*")).sort.each do |file|
              next unless File.file?(file)
              digest.update("file:#{file.sub(dir, "")}\0")
              digest.update(File.read(file))
            end
          end
          digest.final.hexstring
        end

        # Reads -I paths for `path` from a compile_commands.json in its
        # directory or one of its parents.  Missing or malformed databases are
        # ignored: the explicit --include and Ruby headers remain.
        def compile_database_includes(path : String) : Array(String)
          database = find_compile_database(File.dirname(path))
          return [] of String unless database
          read_compile_database(database, path)
        rescue JSON::ParseException | IO::Error
          [] of String
        end

        def read_compile_database(database : String, path : String) : Array(String)
          absolute = File.expand_path(path)
          entries = JSON.parse(File.read(database)).as_a?
          return [] of String unless entries
          entry = entries.find { |item| compile_entry_file?(item, absolute) }
          return [] of String unless entry
          if arguments = entry["arguments"]?.try(&.as_a?)
            return includes_from(arguments.map(&.as_s))
          end
          command = entry["command"]?.try(&.as_s?)
          return [] of String unless command
          includes_from(CommandWords.new(command).words)
        end

        private def find_compile_database(dir : String) : String?
          current = dir
          loop do
            candidate = File.join(current, "compile_commands.json")
            return candidate if File.exists?(candidate)
            parent = File.dirname(current)
            break if parent == current
            current = parent
          end
          nil
        end

        private def compile_entry_file?(entry : JSON::Any, absolute : String) : Bool
          file = entry["file"]?.try(&.as_s?) || return false
          directory = entry["directory"]?.try(&.as_s?) || ""
          return true if file.ends_with?(File.basename(absolute)) && directory.empty?
          candidate = File.expand_path(file, directory)
          candidate == absolute || File.expand_path(file) == absolute
        end

        private def includes_from(flags : Array(String)) : Array(String)
          dirs = [] of String
          flags.each_with_index do |flag, index|
            if flag.starts_with?("-I")
              value = flag[2..]
              dirs << value unless value.empty?
            elsif flag == "-isystem" && (value = flags[index + 1]?)
              dirs << value
            end
          end
          dirs
        end

        # The installed Ruby's header directories, asked of the Ruby on PATH.
        # A missing Ruby or an unusual installation simply yields no extra
        # include path.
        def ruby_header_includes(headers : Array(String) = [] of String) : Array(String)
          ruby_header_info(headers)[:dirs]
        end

        private def parse_json(source : String, path : String) : JSON::Any
          raise ParseError.new("clang produced no AST for #{path}") if source.strip.empty?
          JSON.parse(source)
        end

        private def clang_failure(message : String, path : String) : String
          detail = message.lines.first?.to_s.strip
          detail = "syntax or include error" if detail.empty?
          "clang could not parse #{path}: #{detail}"
        end

        private def builder(path : String, ast : JSON::Any) : LowFile
          functions = [] of LowFunction
          cutoffs = [] of IR::CutoffEvent
          helpers = helper_summaries(ast, path)
          walk(ast, path, functions, cutoffs, helpers)
          cutoffs << file_cutoff(path) if functions.empty?
          LowFile.new(path, functions, cutoffs)
        end

        private def file_cutoff(path : String) : IR::CutoffEvent
          IR::CutoffEvent.new(
            IR::CutoffReason::UnsupportedSyntax,
            File.basename(path),
            "no C function body was found in #{path}",
          )
        end

        private def walk(node : JSON::Any, path : String, functions : Array(LowFunction), cutoffs : Array(IR::CutoffEvent), helpers : Hash(String, HelperSummary)) : Nil
          return unless object = node.as_h?
          if object["kind"]?.try(&.as_s?) == "FunctionDecl"
            function = function_for(object, path, cutoffs, helpers)
            functions << function if function
            return
          end
          object["inner"]?.try(&.as_a?).try &.each { |child| walk(child, path, functions, cutoffs, helpers) }
        end

        private def function_for(node : Hash(String, JSON::Any), path : String, cutoffs : Array(IR::CutoffEvent), helpers : Hash(String, HelperSummary)) : LowFunction?
          body = node["inner"]?.try(&.as_a?).try &.find { |child| child["kind"]?.try(&.as_s?) == "CompoundStmt" }
          return unless body
          return unless same_file?(source_file(node, path), path)
          name = node["name"]?.try(&.as_s?) || "<anonymous>"
          params = parameters(node)

          # One recognizer per function, so the guard and access readers share
          # the parser's single definition of what a guard is.
          recognizer = Recognizer.new(path, helpers)
          result = Cfg.analyze(body, recognizer.hooks, name)

          calls = result.calls
          checks = result.checks
          accesses = result.accesses
          findings = [] of Finding
          accesses.each do |access|
            record_unguarded(access, name, findings)
          end
          recognizer.record_guard_cutoffs(body, name)
          cutoffs.concat(result.cutoffs)
          cutoffs.concat(recognizer.cutoffs)
          ast = JSON::Any.new(node)
          scan = ClampScan.scan_all(ast, name, path)
          LowFunction.new(name, params, calls, checks, accesses, findings, span(ast, path), scan[:clamps], scan[:unrecognised], bounds: BoundsScan.in_function(ast, name, path))
        end

        # Summaries of guard helpers defined in the audited file, one per
        # guarded parameter so callers match each argument by position.
        private def helper_summaries(ast : JSON::Any, path : String) : Hash(String, HelperSummary)
          summaries = {} of String => HelperSummary
          loop do
            previous = summaries.dup
            collect_helpers(ast, path, summaries)
            break if summaries == previous
          end
          summaries
        end

        private def collect_helpers(node : JSON::Any, path : String, summaries : Hash(String, HelperSummary)) : Nil
          object = node.as_h? || return
          if object["kind"]?.try(&.as_s?) == "FunctionDecl"
            name = object["name"]?.try(&.as_s?)
            if name && (summary = helper_summary(object, path, summaries))
              summaries[name] = summary
            end
            return
          end
          object["inner"]?.try(&.as_a?).try &.each { |child| collect_helpers(child, path, summaries) }
        end

        private def helper_summary(node : Hash(String, JSON::Any), path : String, helpers : Hash(String, HelperSummary)) : HelperSummary?
          body = node["inner"]?.try(&.as_a?).try &.find { |child| child["kind"]?.try(&.as_s?) == "CompoundStmt" }
          return unless body
          params = helper_parameters(node)
          return if params.empty?
          guarded = [] of {Int32, String, Hash(String, JSON::Any)}
          params.each_with_index do |(param_name, param), index|
            guarded << {index, param_name, param} if contains_guard_on?(body, param_name, helpers)
          end
          return if guarded.empty?
          base = Recognizer.new(path, helpers)
          name = node["name"]?.try(&.as_s?) || "<helper>"
          result = Cfg.analyze(body, base.hooks, name)
          assigned = base.assigned_variables(body)
          parameters = guarded.map do |index, param_name, param|
            parameter_summary(index, param_name, param, body, base, result, assigned)
          end
          HelperSummary.new(parameters)
        end

        private def helper_parameters(node : Hash(String, JSON::Any)) : Array({String, Hash(String, JSON::Any)})
          params = [] of {String, Hash(String, JSON::Any)}
          (node["inner"]?.try(&.as_a?) || [] of JSON::Any).each do |child|
            object = child.as_h? || next
            next unless object["kind"]?.try(&.as_s?) == "ParmVarDecl"
            param_name = object["name"]?.try(&.as_s?) || next
            params << {param_name, object}
          end
          params
        end

        private def parameter_summary(
          index : Int32,
          param_name : String,
          param : Hash(String, JSON::Any),
          body : JSON::Any,
          recognizer : Recognizer,
          result : Cfg::Result,
          assigned : Array(String),
        ) : ParameterSummary
          param_type = param["type"]?.try(&.as_h?).try(&.["qualType"]?.try(&.as_s?)) || ""
          if param_type.includes?("*") || param_type.includes?("[") || assigned.includes?(param_name)
            return ParameterSummary.new(index, [] of SummaryFact, nil, true)
          end
          statement = [] of SummaryFact
          result.exit_facts.each do |fact|
            next unless fact.variable == param_name
            statement << {type: fact.type, positive: fact.positive?}
          end
          predicate = helper_predicate(body, recognizer, param_name)
          ParameterSummary.new(index, statement, predicate, true)
        end

        private def helper_predicate(body : JSON::Any, recognizer : Recognizer, param_name : String) : SummaryFact?
          statements = body.as_h?.try(&.["inner"]?.try(&.as_a?)) || return
          return unless statements.size == 1
          ret = statements.first.as_h? || return
          return unless ret["kind"]?.try(&.as_s?) == "ReturnStmt"
          expr = ret["inner"]?.try(&.as_a?).try(&.first?) || return
          guard = recognizer.guard_for(expr) || return
          return unless guard[:variable] == param_name
          {type: guard[:type], positive: guard[:positive]}
        end

        private def contains_guard_on?(node : JSON::Any, param_name : String, helpers : Hash(String, HelperSummary)) : Bool
          object = node.as_h? || return false
          if object["kind"]?.try(&.as_s?) == "CallExpr"
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            name = children.first?.try { |child| referenced_name(child) }
            arg = children[1]?.try { |child| referenced_name(child) }
            if name && arg == param_name && (Parser.guard_name?(name) || name == "rb_type")
              return true
            end
            return true if helper_call_guards?(name, children, param_name, helpers)
          end
          children_of(object).any? { |child| contains_guard_on?(child, param_name, helpers) }
        end

        private def helper_call_guards?(name : String?, children : Array(JSON::Any), param_name : String, helpers : Hash(String, HelperSummary)) : Bool
          summary = name.try { |value| helpers[value]? } || return false
          children[1..].each_with_index do |child, index|
            next unless referenced_name(child) == param_name
            return true if summary.parameters.any? { |parameter| parameter.index == index && parameter.may_guard? }
          end
          false
        end

        private def children_of(object : Hash(String, JSON::Any)) : Array(JSON::Any)
          object["inner"]?.try(&.as_a?) || [] of JSON::Any
        end

        private def record_unguarded(access : LowFieldAccess, function : String, findings : Array(Finding)) : Nil
          operation = access.operation
          required = operation.starts_with?("RSTRING") ? "string" : "array"
          variable = access.variable
          if variable && guarded_for(access, variable) == required
            return
          end
          message = if variable && (guarded = guarded_for(access, variable))
                      "#{operation} on #{variable} is guarded as #{guarded}, not #{required}"
                    elsif variable && negated_for?(access, variable, required)
                      "#{operation} on #{variable} is guarded as not #{required}"
                    else
                      "#{operation} on #{variable || "an argument"} has no preceding RB_TYPE_P or Check_Type guard"
                    end
          findings << Finding.new(access.span.file, function, operation, variable, access.span, message)
        end

        private def guarded_for(access : LowFieldAccess, variable : String) : String?
          access.facts.reverse_each do |fact|
            return fact.type if fact.positive? && fact.variable == variable
          end
          nil
        end

        private def negated_for?(access : LowFieldAccess, variable : String, type : String) : Bool
          access.facts.reverse_each do |fact|
            next unless fact.variable == variable && fact.type == type
            return !fact.positive?
          end
          false
        end

        private def parameters(node : Hash(String, JSON::Any)) : Array(String)
          list = node["inner"]?.try(&.as_a?) || [] of JSON::Any
          list.compact_map do |child|
            object = child.as_h?
            next unless object && object["kind"]?.try(&.as_s?) == "ParmVarDecl"
            object["name"]?.try(&.as_s?)
          end
        end

        # The recognizer that reads guards, accesses and spans out of the
        # Clang JSON AST. `parse` builds one per function so nothing is shared
        # between functions; the hooks are handed to `Cfg`.
        class Recognizer
          getter cutoffs : Array(IR::CutoffEvent)
          getter path : String

          def initialize(@path : String, @helpers : Hash(String, HelperSummary) = {} of String => HelperSummary)
            @cutoffs = [] of IR::CutoffEvent
          end

          def hooks : Cfg::Hooks
            value = Cfg::Hooks.new
            value.guard_for = ->(node : JSON::Any) { guard_for(node) }
            value.call_for = ->(object : Hash(String, JSON::Any), _node : JSON::Any) { call_for(object) }
            value.call_guard = ->(call : LowCall) { call_guard_for(call) }
            value.access_operation = ->(name : String) { access_operation(name) }
            value.span = ->(node : JSON::Any) { span(node) || fallback_span }
            value.assigned_of = ->(node : JSON::Any) { assigned_variables(node) }
            value.noreturn = ->(node : JSON::Any) { noreturn_call?(node) }
            value.indirect_write = ->(node : JSON::Any) { indirect_write?(node) }
            value.guard_negates = ->(node : JSON::Any) { guard_negates?(node) }
            value.call_mutation = ->(object : Hash(String, JSON::Any), node : JSON::Any) { mutation_for(object, node) }
            value.statement_guard = ->(node : JSON::Any) { statement_guard_for(node) }
            value.case_type = ->(node : JSON::Any) { case_type(node) }
            value.switch_variable = ->(node : JSON::Any?) { node.try { |child| switch_variable(child) } }
            value
          end

          # --- accesses -----------------------------------------------------

          def access_operation(name : String) : String?
            return "RSTRING_GETMEM" if name == "RSTRING_GETMEM" || name == "rstring_getmem"
            Parser.access_name?(name)
          end

          # --- guard recognition ---------------------------------------------

          # A condition's guard: what holds when it is true. Negation flips
          # the polarity so `if (!RB_TYPE_P(x, T_ARRAY))` protects the else
          # branch, `&&` keeps a guard that holds in every operand, and a
          # `?:` (RB_TYPE_P's __builtin_constant_p fastpath in real headers)
          # keeps the guard only when both arms agree on it.
          def guard_for(node : JSON::Any, positive : Bool = true) : Guard?
            object = node.as_h? || return
            case object["kind"]?.try(&.as_s?)
            when "UnaryOperator"                 then negated_guard(object, positive)
            when "ParenExpr", "ImplicitCastExpr" then first_guard(object, positive)
            when "BinaryOperator"                then binary_guard(object, positive)
            when "ConditionalOperator"           then conditional_guard(object, positive)
            when "CallExpr"                      then call_guard(object, positive)
            end
          end

          private def negated_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
            return unless object["opcode"]?.try(&.as_s?) == "!"
            child = object["inner"]?.try(&.as_a?).try(&.first?)
            child.try { |value| guard_for(value, !positive) }
          end

          private def first_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
            child = object["inner"]?.try(&.as_a?).try(&.first?)
            child.try { |value| guard_for(value, positive) }
          end

          private def binary_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
            opcode = object["opcode"]?.try(&.as_s?)
            return conjunction_guard(object, positive) if opcode == "&&"
            return equality_guard(object, positive) if opcode.in?({"==", "!="})
            nil
          end

          private def conjunction_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
            object["inner"]?.try(&.as_a?).try &.each do |child|
              found = guard_for(child, positive)
              return found if found
            end
            nil
          end

          # `rb_type(x) == T_ARRAY` narrows just like RB_TYPE_P; `!=` narrows
          # the else branch, which positive=false already encodes.
          private def equality_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
            opcode = object["opcode"]?.try(&.as_s?)
            return unless opcode.in?({"==", "!="})
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            children.each do |child|
              next unless child_object = child.as_h?
              name, variable = call_shape(child_object) || next
              next unless name == "rb_type" && variable
              constant = children.find { |other| type_constant?(other) } || next
              return {name: "rb_type_p", variable: variable, type: type_from_name(Parser.referenced_name(constant)), positive: positive != (opcode == "!=")}
            end
            nil
          end

          # The callee name and the first argument's declared name, without the
          # source span `call_for` requires: macro-expanded nodes from a header
          # carry offsets but no line, and guard detection must still see them.
          private def call_shape(object : Hash(String, JSON::Any)) : {String, String?}?
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            name = children.first?.try { |child| Parser.referenced_name(child) } || return
            variable = children[1]?.try { |child| Parser.expression_variable(child) || Parser.referenced_name(child) }
            {name, variable}
          end

          # `rb_type(x) == T_ARRAY` compares against a type constant: an enum
          # constant in the Ruby headers, an integer literal in older stubs.
          private def type_constant?(node : JSON::Any) : Bool
            object = node.as_h? || return false
            return true if object["kind"]?.try(&.as_s?).try(&.in?({"IntegerLiteral", "CharacterLiteral"}))
            if reference = object["referencedDecl"]?.try(&.as_h?)
              return true if reference["kind"]?.try(&.as_s?) == "EnumConstantDecl"
            end
            children = object["inner"]?.try(&.as_a?)
            return false unless children
            # An implicit cast around a constant still names the type constant.
            children.any? { |child| type_constant?(child) }
          end

          # The guarded type of a type constant name: Ruby's enum constants are
          # RUBY_T_STRING / RUBY_T_ARRAY, older stubs and macros use T_STRING /
          # T_ARRAY. Anything else keeps its name so the finding can name it.
          private def type_from_name(name : String?) : String
            return "string" if name && name.ends_with?("T_STRING")
            return "array" if name && name.ends_with?("T_ARRAY")
            name || "another type"
          end

          # A guard on the true edge of `a && guard` still holds, but the
          # false edge only says one of the operands was false, so its
          # negation is not a fact. A ternary guard can be negated only when
          # both arms assert the same guard.
          def guard_negates?(node : JSON::Any) : Bool
            object = node.as_h? || return true
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            case object["kind"]?.try(&.as_s?)
            when "ParenExpr", "ImplicitCastExpr", "CStyleCastExpr"
              child = children.first?
              child ? guard_negates?(child) : true
            when "BinaryOperator"
              object["opcode"]?.try(&.as_s?) != "&&"
            when "ConditionalOperator"
              first = children[1]?
              second = children[2]?
              return false unless first && second
              guard_for(first) == guard_for(second)
            else
              true
            end
          end

          # RB_TYPE_P under Clang expands to a __builtin_constant_p ternary; both
          # arms still check the type, so the guard holds either way. A ternary
          # whose arms disagree does not establish a guard on either path.
          private def conditional_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
            children = object["inner"]?.try(&.as_a?) || return
            return if children.size < 3
            first = guard_for(children[1], positive)
            second = guard_for(children[2], positive)
            return unless first && second && first == second
            first
          end

          private def call_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
            children = object["inner"]?.try(&.as_a?) || return
            name = children.first?.try { |child| Parser.referenced_name(child) } || return
            args = children[1..].map { |child| Parser.expression_variable(child) || Parser.referenced_name(child) }
            if Parser.guard_name?(name)
              variable = args.first? || return
              return {name: name, variable: variable, type: guard_type_for(name, children), positive: positive}
            end
            helper_condition_guard(name, args, positive)
          end

          private def guard_type_for(name : String, children : Array(JSON::Any)) : String
            return "string" if name.starts_with?("rb_string_value")
            return type_from_name(Parser.referenced_name(children[2])) if children.size >= 3
            "another type"
          end

          private def helper_condition_guard(name : String, args : Array(String?), positive : Bool) : Guard?
            summary = @helpers[name]?
            return unless summary
            summary.parameters.each do |parameter|
              predicate = parameter.predicate || next
              variable = args[parameter.index]? || next
              return {name: name, variable: variable, type: predicate[:type], positive: predicate[:positive] == positive}
            end
            nil
          end

          # Calls that do not return: an `if (!guard) rb_raise(...)` protects
          # the statements after it just like an early return, so the CFG
          # gives a noreturn call no path to the following statement.
          NORETURN_CALLS = {"rb_raise", "rb_bug", "rb_fatal", "rb_exc_raise"}

          private def noreturn_call?(node : JSON::Any) : Bool
            object = node.as_h? || return false
            return false unless object["kind"]?.try(&.as_s?) == "CallExpr"
            call_for(object).try { |call| NORETURN_CALLS.includes?(call.name) } || false
          end

          # A guard a plain statement establishes: a string factory result
          # assigned to a variable (`str = rb_str_new_cstr(...)`), or a
          # `Check_Type(x, T_STRING)` / `StringValue(x)` statement.
          def statement_guard_for(node : JSON::Any) : Guard?
            object = node.as_h? || return
            if object["kind"]?.try(&.as_s?) == "CallExpr"
              call = call_for(object)
              return call.try { |low| call_guard_for(low).first? }
            end
            factory_guard_for_object(object)
          end

          private def factory_guard_for_object(object : Hash(String, JSON::Any)) : Guard?
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            case object["kind"]?.try(&.as_s?)
            when "BinaryOperator"
              return unless object["opcode"]?.try(&.as_s?) == "=" && children.size == 2
              factory_guard(children[1], Parser.plain_variable(children[0]))
            when "VarDecl"
              name = object["name"]?.try(&.as_s?) || return
              children.each do |child|
                found = factory_guard(child, name)
                return found if found
              end
            when "DeclStmt"
              children.each do |child|
                found = statement_guard_for(child)
                return found if found
              end
            end
          end

          # `str = rb_str_new(...)` and friends leave the variable holding a
          # String. Header macros wrap the call in a constant-p ternary, so
          # descend through wrappers and accept the guard when every branch is
          # a factory.
          private def factory_guard(node : JSON::Any, variable : String?) : Guard?
            return unless variable
            names = factory_names(node)
            return if names.empty?
            return unless names.all? { |name| Parser.string_factory?(name) }
            {name: names.first, variable: variable, type: "string", positive: true}
          end

          private def factory_names(node : JSON::Any) : Array(String)
            object = node.as_h? || return [] of String
            case object["kind"]?.try(&.as_s?)
            when "CallExpr"
              callee = object["inner"]?.try(&.as_a?).try(&.first?)
              callee ? factory_callee_names(callee) : [] of String
            when "ImplicitCastExpr", "ParenExpr", "CStyleCastExpr", "ConditionalOperator"
              names = [] of String
              each_child(object) { |child| names.concat(factory_names(child)) }
              names.uniq
            else
              [] of String
            end
          end

          # A header macro like rb_str_new() expands to a constant-p ternary
          # whose branches call the real factory, so read only callee names,
          # not arguments.
          private def factory_callee_names(node : JSON::Any) : Array(String)
            object = node.as_h? || return [] of String
            case object["kind"]?.try(&.as_s?)
            when "DeclRefExpr"
              name = Parser.referenced_name(node)
              return [] of String unless name
              return [] of String if name.starts_with?("__builtin_")
              [name.starts_with?("rbimpl_") ? "rb_#{name.lchop("rbimpl_")}" : name]
            when "CallExpr"
              callee = object["inner"]?.try(&.as_a?).try(&.first?)
              callee ? factory_callee_names(callee) : [] of String
            when "ImplicitCastExpr", "ParenExpr", "CStyleCastExpr", "ConditionalOperator", "BinaryOperator"
              names = [] of String
              each_child(object) { |child| names.concat(factory_callee_names(child)) }
              names.uniq
            else
              [] of String
            end
          end

          private def each_child(object : Hash(String, JSON::Any), &block : JSON::Any -> Nil) : Nil
            (object["inner"]?.try(&.as_a?) || [] of JSON::Any).each { |child| block.call(child) }
          end

          # A call statement that itself checks or converts a value:
          # `Check_Type(x, T_ARRAY)` or `StringValue(x)` leave the guard in
          # force for the statements after it.
          def call_guard_for(call : LowCall) : Array(Guard)
            if Parser.guard_name?(call.name)
              variable = call.variable || return [] of Guard
              return [{name: call.name, variable: variable, type: guard_call_type(call), positive: true}]
            end
            summary = @helpers[call.name]?
            return [] of Guard unless summary
            guards = [] of Guard
            summary.parameters.each do |parameter|
              facts = parameter.statement
              next if facts.empty?
              variable = call.arguments[parameter.index]?.try(&.name) || next
              fact = facts.find { |entry| entry[:positive] } || facts.first
              guards << {name: call.name, variable: variable, type: fact[:type], positive: fact[:positive]}
            end
            guards
          end

          # A statement-level guard call carries its type in the second
          # argument (`Check_Type(x, T_STRING)`); StringValue expands to
          # rb_string_value and always yields a String.
          private def guard_call_type(call : LowCall) : String
            return "string" if call.name.starts_with?("rb_string_value")
            type_from_name(call.arguments[1]?.try(&.name))
          end

          # --- switch labels --------------------------------------------------

          def switch_variable(node : JSON::Any) : String?
            return unless object = node.as_h?
            case object["kind"]?.try(&.as_s?)
            when "ParenExpr", "ImplicitCastExpr", "CStyleCastExpr"
              return object["inner"]?.try(&.as_a?).try(&.first?).try { |child| switch_variable(child) }
            when "CallExpr"
              name, variable = call_shape(object) || return
              return variable if variable && name.in?({"rb_type", "RB_BUILTIN_TYPE", "rb_builtin_type"})
            end
            nil
          end

          def case_type(node : JSON::Any) : String?
            object = node.as_h? || return
            return unless object["kind"]?.try(&.as_s?) == "CaseStmt"
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            label = children.first? || return
            return unless type_constant?(label)
            type_from_name(Parser.referenced_name(label))
          end

          # --- calls and assignments ------------------------------------------

          def call_for(node : Hash(String, JSON::Any)) : LowCall?
            children = node["inner"]?.try(&.as_a?) || [] of JSON::Any
            callee = children.first? || return
            name = Parser.referenced_name(callee) || return
            args = [] of LowArgument
            children[1..].each do |child|
              args << argument_for(child)
            end
            span = span(JSON::Any.new(node)) || return
            LowCall.new(name, args, span)
          end

          private def argument_for(node : JSON::Any) : LowArgument
            name = Parser.expression_variable(node) || Parser.referenced_name(node)
            LowArgument.new(name, name || "?")
          end

          def assigned_variables(node : JSON::Any, names : Array(String) = [] of String) : Array(String)
            object = node.as_h? || return names
            kind = object["kind"]?.try(&.as_s?)
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            if variable = assigned_target(kind, object, children)
              names << variable
            end
            children.each { |child| assigned_variables(child, names) }
            names
          end

          # The variable an assignment-like node writes, if any. A write
          # through a pointer, array element or struct field has no plain
          # variable target; `indirect_write?` handles it by invalidating all
          # tracked facts.
          private def assigned_target(kind : String?, object : Hash(String, JSON::Any), children : Array(JSON::Any)) : String?
            opcode = object["opcode"]?.try(&.as_s?)
            writes = (kind == "BinaryOperator" && opcode == "=") ||
                     kind == "CompoundAssignOperator" ||
                     (kind == "UnaryOperator" && opcode.in?({"++", "--"}))
            return Parser.plain_variable(children[0]?) if writes
            return object["name"]?.try(&.as_s?) if kind == "VarDecl"
            nil
          end

          # True when the node contains a write whose target is not a plain
          # local or parameter: `*p = 0`, `arr[i] = 0`, `s->field = 0` and
          # `RSTRING_PTR(v)[0] = 'x'` may change a value tracked through
          # another name.
          def indirect_write?(node : JSON::Any) : Bool
            object = node.as_h? || return false
            kind = object["kind"]?.try(&.as_s?)
            opcode = object["opcode"]?.try(&.as_s?)
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            writes = (kind == "BinaryOperator" && opcode == "=") ||
                     kind == "CompoundAssignOperator" ||
                     (kind == "UnaryOperator" && opcode.in?({"++", "--"}))
            if writes
              target = children[0]?
              return true unless target && Parser.plain_variable(target)
            end
            children.any? { |child| indirect_write?(child) }
          end

          # Facts a call may change through its arguments. Passing the address
          # of a plain local (`&v`, including a cast around it) can only write
          # that local, so only its facts are dropped; a pointer or array
          # argument may alias any tracked local, so all facts are dropped.
          # Literal pointer arguments (`"abc"`, `NULL`) do not alias locals.
          def mutation_for(object : Hash(String, JSON::Any), node : JSON::Any) : Cfg::Mutation?
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            args = children.size > 1 ? children[1..] : [] of JSON::Any
            killed = [] of String
            all = false
            args.each do |arg|
              if address_of?(arg)
                if variable = address_of_plain_variable(arg)
                  killed << variable
                else
                  all = true
                end
              elsif pointer_argument?(arg)
                all = true
              end
            end
            return if !all && killed.empty?
            {all: all, variables: killed.uniq}
          end

          private def address_of?(node : JSON::Any) : Bool
            object = node.as_h? || return false
            if object["kind"]?.try(&.as_s?) == "UnaryOperator" && object["opcode"]?.try(&.as_s?) == "&"
              return true
            end
            (object["inner"]?.try(&.as_a?) || [] of JSON::Any).any? { |child| address_of?(child) }
          end

          private def address_of_plain_variable(node : JSON::Any) : String?
            object = node.as_h? || return
            kind = object["kind"]?.try(&.as_s?)
            if kind == "UnaryOperator"
              return unless object["opcode"]?.try(&.as_s?) == "&"
              return Parser.plain_variable(object["inner"]?.try(&.as_a?).try(&.first?))
            end
            if kind.in?({"ImplicitCastExpr", "ParenExpr", "CStyleCastExpr"})
              (object["inner"]?.try(&.as_a?) || [] of JSON::Any).each do |child|
                found = address_of_plain_variable(child)
                return found if found
              end
            end
            nil
          end

          private def pointer_argument?(node : JSON::Any) : Bool
            return false if literal_argument?(node)
            object = node.as_h? || return false
            type = object["type"]?.try(&.as_h?)
            qual = type.try(&.["qualType"]?.try(&.as_s?)) || ""
            qual.includes?("*") || qual.includes?("[")
          end

          private def literal_argument?(node : JSON::Any) : Bool
            object = node.as_h? || return false
            case object["kind"]?.try(&.as_s?)
            when "StringLiteral", "IntegerLiteral", "CharacterLiteral", "FloatingLiteral", "GNUNullExpr", "PredefinedExpr", "CXXNullPtrLiteralExpr"
              true
            when "ImplicitCastExpr", "ParenExpr", "CStyleCastExpr"
              children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
              !children.empty? && children.all? { |child| literal_argument?(child) }
            else
              false
            end
          end

          # Report guard shapes the dataflow cannot model: a call to a helper
          # that may guard its parameter but has no summary, and a condition
          # containing a guard call in an unmodelled combination (for example
          # `RB_TYPE_P(x, T_STRING) || mode`).
          def record_guard_cutoffs(body : JSON::Any, function_name : String) : Nil
            scan_guard_cutoffs(body, function_name)
          end

          private def scan_guard_cutoffs(node : JSON::Any, function_name : String) : Nil
            object = node.as_h? || return
            kind = object["kind"]?.try(&.as_s?)
            scan_call_cutoff(object, function_name, node) if kind == "CallExpr"
            scan_subscript_cutoff(object, function_name, node) if kind == "ArraySubscriptExpr"
            scan_condition_cutoff(object, kind, function_name)
            (object["inner"]?.try(&.as_a?) || [] of JSON::Any).each do |child|
              scan_guard_cutoffs(child, function_name)
            end
          end

          private def scan_call_cutoff(object : Hash(String, JSON::Any), function_name : String, node : JSON::Any) : Nil
            name = call_shape(object).try(&.[0]) || return
            summary = @helpers[name]? || return
            unresolved = summary.parameters.any? do |parameter|
              parameter.may_guard? && parameter.statement.empty? && parameter.predicate.nil?
            end
            return unless unresolved
            add_cutoff(function_name, "call to helper #{name} may establish a type guard the dataflow does not model", node)
          end

          private def scan_subscript_cutoff(object : Hash(String, JSON::Any), function_name : String, node : JSON::Any) : Nil
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            return unless children.size >= 2 && Parser.index_key(children[1]?).nil?
            base = Parser.expression_variable(children[0]?) || Parser.referenced_name(children[0]?)
            target = base ? "on #{base} " : ""
            add_cutoff(function_name, "array index #{target}is not a known local variable or constant; path facts fall back to the base variable", node)
          end

          private def scan_condition_cutoff(object : Hash(String, JSON::Any), kind : String?, function_name : String) : Nil
            condition = guard_condition(object, kind) || return
            return unless guard_for(condition).nil? && contains_guard_call?(condition)
            add_cutoff(function_name, "condition contains a guard form the dataflow does not model", condition)
          end

          private def guard_condition(object : Hash(String, JSON::Any), kind : String?) : JSON::Any?
            children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
            case kind
            when "IfStmt", "WhileStmt" then children[0]?
            when "ForStmt"             then children[2]?
            when "DoStmt"              then children[1]?
            end
          end

          private def contains_guard_call?(node : JSON::Any) : Bool
            object = node.as_h? || return false
            if object["kind"]?.try(&.as_s?) == "CallExpr"
              shape = call_shape(object)
              name = shape.try(&.[0])
              return true if name && (Parser.guard_name?(name) || name == "rb_type")
              if name && (summary = @helpers[name]?)
                return true if summary.parameters.any? { |parameter| !parameter.predicate.nil? }
              end
            end
            (object["inner"]?.try(&.as_a?) || [] of JSON::Any).any? { |child| contains_guard_call?(child) }
          end

          private def add_cutoff(function_name : String, message : String, node : JSON::Any) : Nil
            @cutoffs << IR::CutoffEvent.new(
              IR::CutoffReason::UnsupportedSyntax,
              function_name,
              message,
              span(node) || fallback_span,
            )
          end

          # --- spans ----------------------------------------------------------

          def span(node : JSON::Any) : IR::SourceSpan?
            Parser.span(node, @path)
          end

          private def fallback_span : IR::SourceSpan
            IR::SourceSpan.new(@path, 1, 1, 1, 1)
          end
        end

        # `rbimpl_RB_TYPE_P_fastpath` is the constant-folded arm of RB_TYPE_P in
        # the shipped Ruby 4.0 headers, so the guard name has to include it.
        GUARDS = {
          "rb_type_p", "rb_check_type", "check_type", "rbimpl_RB_TYPE_P_fastpath",
          "RB_TYPE_P", "Check_Type", "StringValue",
          # `StringValue` and friends are macros over these calls in the
          # shipped headers, so the guard is the expansion, not the spelling.
          "rb_string_value", "rb_string_value_ptr", "rb_string_value_cstr",
        }

        # Ruby C API families whose functions return a String. The prefixes
        # cover the constructors, converters and mutators declared in
        # ruby/internal/intern/string.h, ruby/internal/encoding/string.h,
        # ruby/internal/intern/sprintf.h and the object-to-string helpers.
        # Functions in those headers that return another type are deliberately
        # outside every prefix: rb_str_equal returns a boolean, rb_str_intern a
        # Symbol, rb_str_length and rb_str_to_inum an Integer, rb_str_split an
        # Array, rb_check_string_type a String or nil. Keeping the families
        # narrow means a function this model does not know stays an unguarded
        # access (a false positive) instead of silently becoming a guard.
        STRING_FACTORY_PREFIXES = %w[
          rb_str_new rb_str_buf_new rb_str_dup rb_str_sub rb_str_plus rb_str_times
          rb_str_format rb_str_to_str rb_str_to_interned_str rb_str_drop_bytes
          rb_str_inspect rb_str_dump rb_str_succ rb_str_tmp_new rb_str_resurrect
          rb_str_scrub rb_str_encode rb_str_export rb_str_conv_enc rb_str_ellipsize
          rb_str_cat rb_str_buf_cat rb_str_buf_append rb_str_append rb_str_concat
          rb_str_replace rb_str_resize rb_str_freeze rb_str_locktmp rb_str_unlocktmp
          rb_str_vcatf
          rb_usascii_str_new rb_utf8_str_new rb_enc_str_new rb_enc_str_buf_cat
          rb_enc_uint_chr rb_external_str_new rb_locale_str_new rb_filesystem_str_new
          rb_sprintf rb_vsprintf rb_enc_sprintf rb_enc_vsprintf rb_f_sprintf
          rb_obj_as_string rb_any_to_s rb_id2str rb_sym2str rb_sym_to_s
          rb_interned_str rb_enc_interned_str rb_inspect rb_ary_to_s rb_big2str
          rb_fix2str rb_econv_str_ rb_econv_substr_
        ]

        def string_factory?(name : String) : Bool
          STRING_FACTORY_PREFIXES.any? { |prefix| name.starts_with?(prefix) }
        end

        ACCESSES = {
          "rarray_len"   => "RARRAY_LEN",
          "rb_array_len" => "RARRAY_LEN",
          "RARRAY_LEN"   => "RARRAY_LEN",
          "rarray_ptr"   => "RARRAY_PTR",
          "RARRAY_PTR"   => "RARRAY_PTR",
          "rstring_len"  => "RSTRING_LEN",
          "RSTRING_LEN"  => "RSTRING_LEN",
          "rstring_ptr"  => "RSTRING_PTR",
          "RSTRING_PTR"  => "RSTRING_PTR",
        }

        def guard_name?(name : String) : Bool
          GUARDS.includes?(name)
        end

        def access_name?(name : String) : String?
          ACCESSES[name]?
        end

        protected def referenced_name(node : JSON::Any?) : String?
          value = node || return
          return unless object = value.as_h?
          if reference = object["referencedDecl"]?.try(&.as_h?)
            name = reference["name"]?.try(&.as_s?)
            return name if name
          end
          object["inner"]?.try(&.as_a?).try &.each do |child|
            found = referenced_name(child)
            return found if found
          end
          nil
        end

        # A path naming a value expression: a local/parameter, a struct
        # field (`s->field`, `s.field`), an array subscript keyed by a
        # constant or known local variable (`arr[0]`, `arr[i]`) or a
        # dereference (`*p`). Keeping the field or index in the name stops one
        # guarded field or element from standing in for another.
        protected def expression_variable(node : JSON::Any?) : String?
          value = node || return
          object = value.as_h? || return
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          case object["kind"]?.try(&.as_s?)
          when "ParenExpr", "ImplicitCastExpr", "CStyleCastExpr"
            expression_variable(children.first?)
          when "DeclRefExpr"
            variable_reference(object["referencedDecl"]?.try(&.as_h?))
          when "MemberExpr"
            member_path(object, children)
          when "ArraySubscriptExpr"
            subscript_path(children)
          when "UnaryOperator"
            dereference_path(object, children)
          end
        end

        private def variable_reference(reference : Hash(String, JSON::Any)?) : String?
          return unless reference
          kind = reference["kind"]?.try(&.as_s?)
          return unless kind && kind.in?({"VarDecl", "ParmVarDecl"})
          reference["name"]?.try(&.as_s?)
        end

        private def member_path(object : Hash(String, JSON::Any), children : Array(JSON::Any)) : String?
          name = object["name"]?.try(&.as_s?) || return
          base = expression_variable(children.first?) || return
          arrow = object["isArrow"]?.try(&.as_bool?) ? "->" : "."
          "#{base}#{arrow}#{name}"
        end

        # An index keyed by a constant or known local variable keeps its own
        # path; any other index conservatively falls back to the base variable
        # and is reported as a cutoff by `Recognizer#record_guard_cutoffs`.
        private def subscript_path(children : Array(JSON::Any)) : String?
          base = expression_variable(children[0]?) || return
          index = index_key(children[1]?) || return base
          "#{base}[#{index}]"
        end

        private def dereference_path(object : Hash(String, JSON::Any), children : Array(JSON::Any)) : String?
          return unless object["opcode"]?.try(&.as_s?) == "*"
          operand = expression_variable(children.first?) || return
          "*#{operand}"
        end

        protected def index_key(node : JSON::Any?) : String?
          value = node || return
          object = value.as_h? || return
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          case object["kind"]?.try(&.as_s?)
          when "ParenExpr", "ImplicitCastExpr", "CStyleCastExpr"
            index_key(children.first?)
          when "IntegerLiteral", "CharacterLiteral"
            object["value"]?.try(&.as_s?)
          when "DeclRefExpr"
            reference = object["referencedDecl"]?.try(&.as_h?) || return
            kind = reference["kind"]?.try(&.as_s?)
            return unless kind && kind.in?({"VarDecl", "ParmVarDecl", "EnumConstantDecl"})
            reference["name"]?.try(&.as_s?)
          end
        end

        # A plain local or parameter reference, unwrapping parentheses. Any
        # other lvalue (dereference, subscript, member access) is an indirect
        # write rather than a direct variable assignment.
        protected def plain_variable(node : JSON::Any?) : String?
          value = node || return
          object = value.as_h? || return
          case object["kind"]?.try(&.as_s?)
          when "ParenExpr"
            children = object["inner"]?.try(&.as_a?)
            plain_variable(children.try(&.first?))
          when "DeclRefExpr"
            reference = object["referencedDecl"]?.try(&.as_h?)
            return unless reference
            kind = reference["kind"]?.try(&.as_s?)
            return unless kind && kind.in?({"VarDecl", "ParmVarDecl"})
            reference["name"]?.try(&.as_s?)
          end
        end

        private def source_file(node : Hash(String, JSON::Any), fallback : String) : String
          location(node, fallback)[0]
        end

        private def same_file?(file : String, path : String) : Bool
          File.expand_path(file) == File.expand_path(path)
        rescue
          false
        end

        # Clang puts a macro expansion's spelling in the header and its
        # expansion location in the audited C file. The expansion location is
        # the one a reviewer can open.
        private def location(node : Hash(String, JSON::Any), fallback : String) : {String, Int32, Int32}
          range = node["range"]?.try(&.as_h?)
          begin_node = range.try(&.["begin"]?).try(&.as_h?)
          {"expansionLoc", "spellingLoc"}.each do |key|
            if found = located(begin_node.try(&.[key]?).try(&.as_h?), fallback)
              return found
            end
          end
          if found = located(begin_node, fallback)
            return found
          end
          if loc = node["loc"]?.try(&.as_h?)
            line = loc["line"]?.try(&.as_i?) || 1
            col = loc["col"]?.try(&.as_i?) || 1
            file = loc["file"]?.try(&.as_s?) || fallback
            return {file, line.to_i, col.to_i}
          end
          {fallback, 1, 1}
        end

        private def located(loc : Hash(String, JSON::Any)?, fallback : String) : {String, Int32, Int32}?
          loc || return
          line = loc["line"]?.try(&.as_i?)
          col = loc["col"]?.try(&.as_i?)
          return unless line && col
          file = loc["file"]?.try(&.as_s?) || fallback
          {file, line.to_i, col.to_i}
        end

        def span(node : JSON::Any, fallback : String = "") : IR::SourceSpan?
          object = node.as_h? || return
          file, line, col = location(object, fallback)
          IR::SourceSpan.new(file, line, col, line, col + 1)
        rescue
          nil
        end
      end
    end
  end
end
