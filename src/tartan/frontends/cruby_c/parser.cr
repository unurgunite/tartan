require "json"
require "process"

require "./low_ir"

module Tartan
  module Frontends
    module CrubyC
      # Raised when the Clang driver is missing or its AST cannot be read.
      class ParseError < Exception
      end

      # Parses C with Clang's JSON AST and builds the small LowIR the audit
      # needs: functions, calls, type checks and field accesses with spans.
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

        # The type facts that hold on the path reaching a statement. `live`
        # answers whether a variable is currently guaranteed to hold a type;
        # `facts` keeps every positive and negative fact in path order, so a
        # check or an access can carry the conditions that justify it.
        class PathFacts
          getter live : Hash(String, String)
          getter facts : Array(PathFact)

          def initialize(
            @live : Hash(String, String) = {} of String => String,
            @facts : Array(PathFact) = [] of PathFact,
          )
          end

          def dup : PathFacts
            PathFacts.new(@live.dup, @facts.dup)
          end

          def guarded_as(variable : String) : String?
            @live[variable]?
          end

          # Record a guard on the path: a positive guard asserts the type, a
          # negative guard withdraws it.
          def apply(guard : Guard) : Nil
            variable = guard[:variable]
            if guard[:positive]
              @live[variable] = guard[:type]
            else
              @live.delete(variable)
            end
            @facts << PathFact.new(variable, guard[:type], guard[:positive])
          end

          # An assignment replaces the variable's value, so facts about the
          # old value no longer hold on the path.
          def assign(variable : String) : Nil
            @live.delete(variable)
            @facts.reject! { |fact| fact.variable == variable }
          end

          def drop(variable : String) : Nil
            @live.delete(variable)
          end

          # Facts after a goto label or another join with unknown incoming
          # paths cannot reuse facts from before the join.
          def reset : Nil
            @live.clear
            @facts.clear
          end

          # True when the latest fact for this variable and type is negative.
          def negated?(variable : String, type : String) : Bool
            @facts.reverse_each do |fact|
              next unless fact.variable == variable && fact.type == type
              return !fact.positive?
            end
            false
          end
        end

        CLANG_ENV = "TARTAN_CLANG"
        CLANG     = "clang"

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
              return match[1].to_i32
            end
          end
          nil
        end

        def parse(path : String, includes : Array(String) = [] of String) : LowFile
          clang = ENV[CLANG_ENV]? || Process.find_executable(CLANG)
          raise ParseError.new("clang not found on PATH (set #{CLANG_ENV})") unless clang
          output = IO::Memory.new
          error = IO::Memory.new
          status = Process.run(clang, arguments(path, includes), output: output, error: error)
          ast = parse_json(output.to_s, path)
          file = builder(path, ast)
          if !status.success? && file.functions.empty?
            raise ParseError.new(clang_failure(error.to_s, path))
          end
          file
        rescue ex : JSON::ParseException
          raise ParseError.new("clang produced invalid AST JSON for #{path}: #{ex.message}")
        end

        private def arguments(path : String, includes : Array(String)) : Array(String)
          args = ["-Xclang", "-ast-dump=json", "-fsyntax-only"]
          effective_includes(path, includes).each { |dir| args << "-I#{dir}" }
          args << path
          args
        end

        # Include directories for a translation unit: the explicit ones win,
        # then any entry for this file in a compile_commands.json beside it or
        # above it, then the Ruby headers of the Ruby running the tool.
        def effective_includes(path : String, includes : Array(String)) : Array(String)
          dirs = includes.dup
          compile_database_includes(path).each { |dir| dirs << dir unless dirs.includes?(dir) }
          if dirs.empty?
            ruby_header_includes.each { |dir| dirs << dir unless dirs.includes?(dir) }
          end
          dirs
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
        def ruby_header_includes : Array(String)
          ruby = Process.find_executable("ruby")
          return [] of String unless ruby
          output = IO::Memory.new
          status = Process.run(ruby, ["-rrbconfig", "-e", %q(print RbConfig::CONFIG["rubyhdrdir"], "\n", RbConfig::CONFIG["rubyarchhdrdir"])], output: output, error: Process::Redirect::Close)
          return [] of String unless status.success?
          output.to_s.lines.map(&.strip).reject(&.empty?).select { |dir| Dir.exists?(dir) }
        rescue File::Error
          [] of String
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
          walk(ast, path, functions, cutoffs)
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

        private def walk(node : JSON::Any, path : String, functions : Array(LowFunction), cutoffs : Array(IR::CutoffEvent)) : Nil
          return unless object = node.as_h?
          if object["kind"]?.try(&.as_s?) == "FunctionDecl"
            function = function_for(object, path, cutoffs)
            functions << function if function
            return
          end
          object["inner"]?.try(&.as_a?).try &.each { |child| walk(child, path, functions, cutoffs) }
        end

        private def function_for(node : Hash(String, JSON::Any), path : String, cutoffs : Array(IR::CutoffEvent)) : LowFunction?
          body = node["inner"]?.try(&.as_a?).try &.find { |child| child["kind"]?.try(&.as_s?) == "CompoundStmt" }
          return unless body
          file = source_file(node, path)
          return unless same_file?(file, path)
          name = node["name"]?.try(&.as_s?) || "<anonymous>"
          params = parameters(node)
          calls = [] of LowCall
          checks = [] of LowCheck
          accesses = [] of LowFieldAccess
          findings = [] of Finding
          visit(body, name, path, calls, checks, accesses, findings, cutoffs, PathFacts.new)
          clamps = ClampScan.in_function(JSON::Any.new(node), name, path)
          bounds = BoundsScan.in_function(JSON::Any.new(node), name, path)
          LowFunction.new(name, params, calls, checks, accesses, findings, span(JSON::Any.new(node), path), clamps, bounds: bounds)
        end

        private def parameters(node : Hash(String, JSON::Any)) : Array(String)
          list = node["inner"]?.try(&.as_a?) || [] of JSON::Any
          list.compact_map do |child|
            object = child.as_h?
            next unless object && object["kind"]?.try(&.as_s?) == "ParmVarDecl"
            object["name"]?.try(&.as_s?)
          end
        end

        # Visit one statement with the guards that reach it. A guard is only
        # carried into the then-branch, so `if (RB_TYPE_P(x, T_ARRAY))` protects
        # the body while the code after the if is checked independently.
        private def visit(
          node : JSON::Any,
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          return unless object = node.as_h?
          case object["kind"]?.try(&.as_s?)
          when "IfStmt"                                     then visit_if(object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          when "CallExpr"                                   then visit_call(object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          when "CompoundStmt"                               then visit_compound(object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          when "ForStmt", "WhileStmt", "DoStmt"             then visit_loop(object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          when "LabelStmt"                                  then visit_label(object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          when "SwitchStmt", "GotoStmt", "IndirectGotoStmt" then visit_unsupported(node, object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          else                                                   each_child(object) { |child| visit_with_post_guard(child, function, path, calls, checks, accesses, findings, cutoffs, guards) }
          end
        end

        # A switch on `rb_type(v)` or `RB_BUILTIN_TYPE(v)` protects each case
        # body with the type constant of that label; a default or an unknown
        # label drops the guard.  Other switches still walk every branch, so
        # a statement guard inside a case protects the rest of that case.
        private def visit_switch(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          condition = children[0]?
          condition.try { |child| visit(child, function, path, calls, checks, accesses, findings, cutoffs, guards.dup) }
          variable = condition.try { |child| switch_variable(child) }
          children[1]?.try do |body|
            switch_body(body, variable, function, path, calls, checks, accesses, findings, cutoffs, guards)
          end
        end

        private def switch_variable(node : JSON::Any) : String?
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

        private def switch_body(
          node : JSON::Any,
          variable : String?,
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          object = node.as_h? || return
          return switch_item(node, variable, function, path, calls, checks, accesses, findings, cutoffs, guards) unless object["kind"]?.try(&.as_s?) == "CompoundStmt"
          previous_terminates = true
          each_child(object) do |child|
            fell_through = switch_entry(child, variable, function, path, cutoffs, guards, previous_terminates)
            switch_item(child, variable, function, path, calls, checks, accesses, findings, cutoffs, guards, fell_through)
            previous_terminates = switch_item_terminates?(child.as_h?)
          end
        end

        private def switch_entry(
          child : JSON::Any,
          variable : String?,
          function : String,
          path : String,
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
          previous_terminates : Bool,
        ) : Bool
          label = child.as_h?.try { |object| case_label?(object) }
          fell_through = !!(label && !previous_terminates)
          return fell_through unless fell_through && variable
          facts_unknown_cutoff(child, function, path, cutoffs,
            "fallthrough into a case label joins paths with different type guards")
          guards.drop(variable)
          true
        end

        private def case_label?(object : Hash(String, JSON::Any)) : Bool
          object["kind"]?.try(&.as_s?).in?({"CaseStmt", "DefaultStmt"})
        end

        # Whether one item of a switch body definitely leaves the switch or the
        # function. A conditional break inside a case still falls through.
        private def switch_item_terminates?(object : Hash(String, JSON::Any)?) : Bool
          object || return false
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          statements = case object["kind"]?.try(&.as_s?)
                       when "CaseStmt"    then children[1..]? || [] of JSON::Any
                       when "DefaultStmt" then children
                       else                    return terminates?(JSON::Any.new(object))
                       end
          statements.last?.try { |last| terminates?(last) } || false
        end

        private def switch_item(
          node : JSON::Any,
          variable : String?,
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
          fell_through : Bool = false,
        ) : Nil
          object = node.as_h? || return
          case object["kind"]?.try(&.as_s?)
          when "CaseStmt", "DefaultStmt"
            apply_case_guard(object, variable, guards) unless fell_through
            each_case_statement(object, variable, function, path, calls, checks, accesses, findings, cutoffs, guards)
          else
            switch_statement(node, object, variable, function, path, calls, checks, accesses, findings, cutoffs, guards)
          end
        end

        private def switch_statement(
          node : JSON::Any,
          object : Hash(String, JSON::Any),
          variable : String?,
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          visit_with_post_guard(node, function, path, calls, checks, accesses, findings, cutoffs, guards)
          guards.drop(variable) if variable && terminates_case?(object)
        end

        # An arm that leaves through break or return does not hand its type
        # guard to the statements the AST still lists after it.
        private def terminates_case?(object : Hash(String, JSON::Any)) : Bool
          object["kind"]?.try(&.as_s?).in?({"BreakStmt", "ReturnStmt"})
        end

        private def each_case_statement(
          object : Hash(String, JSON::Any),
          variable : String?,
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          start = object["kind"]?.try(&.as_s?) == "CaseStmt" ? 1 : 0
          children[start..]?.try &.each { |child| switch_item(child, variable, function, path, calls, checks, accesses, findings, cutoffs, guards) }
        end

        private def apply_case_guard(object : Hash(String, JSON::Any), variable : String?, guards : PathFacts) : Nil
          return unless variable
          if object["kind"]?.try(&.as_s?) == "CaseStmt"
            label = object["inner"]?.try(&.as_a?).try(&.first?)
            if label && type_constant?(label)
              type = type_from_name(referenced_name(label))
              guards.apply({name: "switch_label", variable: variable, type: type, positive: true})
              return
            end
          end
          guards.drop(variable)
        end

        private def visit_unsupported(
          node : JSON::Any,
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          return if visit_special(object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          unsupported_cutoff(node, object, function, path, cutoffs)
          each_child(object) { |child| visit(child, function, path, calls, checks, accesses, findings, cutoffs, guards.dup) }
        end

        # Switch cases and goto labels are handled in place instead of being
        # reported as unsupported; anything else stays a cutoff.
        private def visit_special(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Bool
          case object["kind"]?.try(&.as_s?)
          when "SwitchStmt" then visit_switch(object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          when "GotoStmt"   then visit_goto(object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          else                   return false
          end
          true
        end

        private def visit_compound(
          node : Hash(String, JSON::Any),
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          current = guards.dup
          each_child(node) do |child|
            visit_with_post_guard(child, function, path, calls, checks, accesses, findings, cutoffs, current)
          end
        end

        private def visit_with_post_guard(
          node : JSON::Any,
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          visit(node, function, path, calls, checks, accesses, findings, cutoffs, guards)
          assigned_variables(node).each { |variable| guards.assign(variable) }
          post_guard(node).try { |guard| guards.apply(guard) }
        end

        # Variables whose value a statement may replace. Facts about the old
        # value no longer hold after the statement, whatever branch wrote it.
        private def assigned_variables(node : JSON::Any, names : Array(String) = [] of String) : Array(String)
          object = node.as_h? || return names
          case object["kind"]?.try(&.as_s?)
          when "BinaryOperator"
            if object["opcode"]?.try(&.as_s?) == "="
              children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
              if variable = children[0]?.try { |child| referenced_name(child) }
                names << variable
              end
            end
          when "VarDecl"
            if name = object["name"]?.try(&.as_s?)
              names << name
            end
          end
          each_child(object) { |child| assigned_variables(child, names) }
          names
        end

        # While and for conditions protect the body; a do-while body runs
        # before its condition, so it is checked without that guard.
        private def visit_loop(
          node : Hash(String, JSON::Any),
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          children = node["inner"]?.try(&.as_a?) || [] of JSON::Any
          kind = node["kind"]?.try(&.as_s?)
          condition, body = loop_parts(kind, children)
          guard = loop_condition_guard(condition, function, path, calls, checks, accesses, findings, cutoffs, guards)
          body_guards = guards.dup
          body_guards.apply(guard) if guard && kind != "DoStmt"
          body.try { |child| visit(child, function, path, calls, checks, accesses, findings, cutoffs, body_guards) }
          body.try { |child| drop_loop_writes(child, function, path, cutoffs, guards) }
          (children - [condition, body].compact).each { |child| visit_optional(child, function, path, calls, checks, accesses, findings, cutoffs, guards) }
        end

        private def drop_loop_writes(
          body : JSON::Any,
          function : String,
          path : String,
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          assigned_variables(body).each do |variable|
            if guards.guarded_as(variable)
              facts_unknown_cutoff(body, function, path, cutoffs,
                "loop body writes #{variable}, so the guard from before the loop may not hold on every iteration")
            end
            guards.assign(variable)
          end
        end

        private def loop_condition_guard(
          condition : JSON::Any?,
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Guard?
          return unless condition
          visit(condition, function, path, calls, checks, accesses, findings, cutoffs, guards.dup)
          guard_for(condition)
        end

        private def loop_parts(kind : String?, children : Array(JSON::Any)) : {JSON::Any?, JSON::Any?}
          case kind
          when "WhileStmt" then {children[0]?, children[1]?}
          when "DoStmt"    then {children[1]?, children[0]?}
          when "ForStmt"   then {children[2]?, children.find { |child| child["kind"]?.try(&.as_s?) == "CompoundStmt" }}
          else                  {nil, nil}
          end
        end

        # A goto label joins paths the audit cannot order: the fallthrough
        # walk sees only one of them. A label therefore drops the facts from
        # before it and records a cutoff instead of claiming a guard the
        # visit happened to see.
        private def visit_label(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          unless guards.live.empty?
            label = object["name"]?.try(&.as_s?) || "label"
            facts_unknown_cutoff(JSON::Any.new(object), function, path, cutoffs,
              "goto label #{label} joins paths with unknown type facts")
            guards.reset
          end
          each_child(object) do |child|
            visit_with_post_guard(child, function, path, calls, checks, accesses, findings, cutoffs, guards)
          end
        end

        # A goto stays inside its function and its label is a sibling
        # statement; the label records the join it cannot order.
        private def visit_goto(
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          each_child(object) { |child| visit_with_post_guard(child, function, path, calls, checks, accesses, findings, cutoffs, guards) }
        end

        private def facts_unknown_cutoff(
          node : JSON::Any,
          function : String,
          path : String,
          cutoffs : Array(IR::CutoffEvent),
          message : String,
        ) : Nil
          cutoffs << IR::CutoffEvent.new(
            IR::CutoffReason::UnsupportedSyntax,
            function,
            message,
            span(node, path),
          )
        end

        private def unsupported_cutoff(
          node : JSON::Any,
          object : Hash(String, JSON::Any),
          function : String,
          path : String,
          cutoffs : Array(IR::CutoffEvent),
        ) : Nil
          kind = object["kind"]?.try(&.as_s?) || "statement"
          cutoffs << IR::CutoffEvent.new(
            IR::CutoffReason::UnsupportedSyntax,
            function,
            "#{kind} is outside the supported CRuby C subset",
            span(node, path),
          )
        end

        private def visit_if(
          node : Hash(String, JSON::Any),
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          children = node["inner"]?.try(&.as_a?) || [] of JSON::Any
          condition = children[0]?
          condition.try { |child| visit(child, function, path, calls, checks, accesses, findings, cutoffs, guards.dup) }
          then_guards, else_guards = branch_guards(condition, guards)
          visit_optional(children[1]?, function, path, calls, checks, accesses, findings, cutoffs, then_guards)
          visit_optional(children[2]?, function, path, calls, checks, accesses, findings, cutoffs, else_guards)
        end

        private def branch_guards(condition : JSON::Any?, guards : PathFacts) : {PathFacts, PathFacts}
          then_guards = guards.dup
          else_guards = guards.dup
          condition.try do |child|
            guard_for(child).try do |guard|
              then_guards.apply(guard)
              else_guards.apply(guard.merge(positive: !guard[:positive]))
            end
          end
          {then_guards, else_guards}
        end

        private def visit_optional(
          node : JSON::Any?,
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          node.try { |child| visit(child, function, path, calls, checks, accesses, findings, cutoffs, guards) }
        end

        private def visit_call(
          node : Hash(String, JSON::Any),
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : PathFacts,
        ) : Nil
          call = call_for(node, path)
          return unless call
          calls << call
          classify_call(call, function, checks, accesses, findings, guards)
          each_child(node) { |child| visit(child, function, path, calls, checks, accesses, findings, cutoffs, guards) }
        end

        private def classify_call(
          call : LowCall,
          function : String,
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          guards : PathFacts,
        ) : Nil
          name = call.name
          if guard_name?(name)
            checks << LowCheck.new(name, call.variable, call.span, guards.facts.dup)
            if variable = call.variable
              guards.apply({name: name, variable: variable, type: guard_call_type(name, call), positive: true})
            end
          elsif operation = access_name?(name)
            accesses << LowFieldAccess.new(operation, call.variable, call.span, guards.facts.dup)
            record_unguarded(call, function, operation, findings, guards)
          elsif getmem?(name)
            accesses << LowFieldAccess.new("RSTRING_GETMEM", call.variable, call.span, guards.facts.dup)
            record_unguarded(call, function, "RSTRING_GETMEM", findings, guards)
          end
        end

        private def getmem?(name : String) : Bool
          name == "RSTRING_GETMEM" || name == "rstring_getmem"
        end

        private def record_unguarded(
          call : LowCall,
          function : String,
          operation : String,
          findings : Array(Finding),
          guards : PathFacts,
        ) : Nil
          required = operation.starts_with?("RSTRING") ? "string" : "array"
          return if (variable = call.variable) && guards.guarded_as(variable) == required
          message = if (variable = call.variable) && (guarded = guards.guarded_as(variable))
                      "#{operation} on #{variable} is guarded as #{guarded}, not #{required}"
                    elsif (variable = call.variable) && guards.negated?(variable, required)
                      "#{operation} on #{variable} is guarded as not #{required}"
                    else
                      "#{operation} on #{call.variable || "an argument"} has no preceding RB_TYPE_P or Check_Type guard"
                    end
          findings << Finding.new(call.span.file, function, operation, call.variable, call.span, message)
        end

        # A statement-level guard call carries its type in the second argument
        # (`Check_Type(x, T_STRING)`); StringValue expands to rb_string_value
        # and always yields a String.
        private def guard_call_type(name : String, call : LowCall) : String
          return "string" if name.starts_with?("rb_string_value")
          type_from_name(call.arguments[1]?.try(&.name))
        end

        private def each_child(node : Hash(String, JSON::Any), &block : JSON::Any -> Nil) : Nil
          node["inner"]?.try(&.as_a?).try &.each { |child| block.call(child) }
        end

        private def call_for(node : Hash(String, JSON::Any), path : String) : LowCall?
          children = node["inner"]?.try(&.as_a?) || [] of JSON::Any
          callee = children.first? || return
          name = referenced_name(callee)
          return unless name
          args = children[1..].compact_map { |child| argument_for(child) }
          span = span(JSON::Any.new(node), path) || return
          LowCall.new(name, args, span)
        end

        private def argument_for(node : JSON::Any) : LowArgument?
          name = referenced_name(node)
          LowArgument.new(name, name || "?") if name
        end

        private def referenced_name(node : JSON::Any) : String?
          return unless object = node.as_h?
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

        # A guard is {check name, variable, holds when the condition is true}.
        # Negation flips the holds flag so `if (!RB_TYPE_P(x, T_ARRAY))` only
        # protects the else branch, `&&` keeps a guard that is true in both
        # operands, and a `?:` (RB_TYPE_P's __builtin_constant_p fastpath in
        # real headers) keeps the guard only when both arms agree on it.
        private def guard_for(node : JSON::Any, positive : Bool = true) : Guard?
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

        private def binary_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
          opcode = object["opcode"]?.try(&.as_s?)
          return conjunction_guard(object, positive) if opcode == "&&"
          return equality_guard(object, positive) if opcode.in?({"==", "!="})
          nil
        end

        private def first_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
          child = object["inner"]?.try(&.as_a?).try(&.first?)
          child.try { |value| guard_for(value, positive) }
        end

        private def conjunction_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
          return unless object["opcode"]?.try(&.as_s?) == "&&"
          object["inner"]?.try(&.as_a?).try &.each do |child|
            found = guard_for(child, positive)
            return found if found
          end
          nil
        end

        # `rb_type(x) == T_ARRAY` narrows just like RB_TYPE_P; `!=` narrows the
        # else branch, which positive=false already encodes.
        private def equality_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
          opcode = object["opcode"]?.try(&.as_s?)
          return unless opcode.in?({"==", "!="})
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          children.each do |child|
            next unless child_object = child.as_h?
            name, variable = call_shape(child_object) || next
            next unless name == "rb_type" && variable
            constant = children.find { |other| type_constant?(other) } || next
            return {name: "rb_type_p", variable: variable, type: type_from_name(referenced_name(constant)), positive: positive != (opcode == "!=")}
          end
          nil
        end

        # The callee name and the first argument's declared name, without the
        # source span `call_for` requires: macro-expanded nodes from a header
        # carry offsets but no line, and guard detection must still see them.
        private def call_shape(object : Hash(String, JSON::Any)) : {String, String?}?
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          name = children.first?.try { |child| referenced_name(child) } || return
          variable = children[1]?.try { |child| referenced_name(child) }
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

        # RB_TYPE_P under Clang expands to a __builtin_constant_p ternary; both
        # arms still check the type, so the guard holds either way.
        private def conditional_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          children.each do |child|
            found = guard_for(child, positive)
            return found if found
          end
          nil
        end

        private def call_guard(object : Hash(String, JSON::Any), positive : Bool) : Guard?
          name, variable = call_shape(object) || return
          return unless guard_name?(name) && variable
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          type = if name.starts_with?("rb_string_value")
                   "string"
                 elsif children.size >= 3
                   type_from_name(referenced_name(children[2]))
                 else
                   "another type"
                 end
          {name: name, variable: variable, type: type, positive: positive}
        end

        # An `if` whose branch returns can leave its condition's guard in force
        # for the statements that follow: `if (!guard) return;` protects the
        # rest of the function.
        private def post_guard(node : JSON::Any) : Guard?
          object = node.as_h? || return
          case object["kind"]?.try(&.as_s?)
          when "IfStmt"         then if_post_guard(object)
          when "VarDecl"        then declaration_guard(object)
          when "DeclStmt"       then decl_stmt_guard(object)
          when "BinaryOperator" then assignment_guard(object)
          when "CallExpr"       then call_guard(object, true)
          end
        end

        private def if_post_guard(object : Hash(String, JSON::Any)) : Guard?
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          guard = children[0]?.try { |child| guard_for(child) }
          return unless guard
          if children[1]?.try { |child| terminates?(child) }
            guard.merge(positive: !guard[:positive])
          elsif children[2]?.try { |child| terminates?(child) }
            guard
          end
        end

        private def decl_stmt_guard(object : Hash(String, JSON::Any)) : Guard?
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          children.each do |child|
            child_object = child.as_h?
            next unless child_object && child_object["kind"]?.try(&.as_s?) == "VarDecl"
            found = declaration_guard(child_object)
            return found if found
          end
        end

        private def declaration_guard(object : Hash(String, JSON::Any)) : Guard?
          name = object["name"]?.try(&.as_s?)
          return unless name
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          children.each do |child|
            found = factory_guard(child, name)
            return found if found
          end
        end

        private def assignment_guard(object : Hash(String, JSON::Any)) : Guard?
          return unless object["opcode"]?.try(&.as_s?) == "="
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          return unless children.size == 2
          factory_guard(children[1], children[0].try { |child| referenced_name(child) })
        end

        # `str = rb_str_new(...)` and friends leave the variable holding a String.
        # Header macros wrap the call in a constant-p ternary, so descend through
        # wrappers and accept the guard when every branch is a factory.
        private def factory_guard(node : JSON::Any, variable : String?) : Guard?
          return unless variable
          names = factory_names(node)
          return if names.empty?
          return unless names.all? { |name| string_factory?(name) }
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

        # A header macro like rb_str_new() expands to a constant-p ternary whose
        # branches call the real factory, so read only callee names, not arguments.
        private def factory_callee_names(node : JSON::Any) : Array(String)
          object = node.as_h? || return [] of String
          case object["kind"]?.try(&.as_s?)
          when "DeclRefExpr"
            name = referenced_name(node)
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

        private def referenced_names(node : JSON::Any) : Array(String)
          names = [] of String
          collect_referenced_names(node, names)
          names
        end

        private def collect_referenced_names(node : JSON::Any, names : Array(String)) : Nil
          return unless object = node.as_h?
          if name = object["referencedDecl"]?.try(&.as_h?).try(&.["name"]?).try(&.as_s?)
            names << name
          end
          each_child(object) { |child| collect_referenced_names(child, names) }
        end

        private def terminates?(node : JSON::Any) : Bool
          object = node.as_h? || return false
          kind = object["kind"]?.try(&.as_s?)
          return true if kind.in?({"ReturnStmt", "BreakStmt", "ContinueStmt", "GotoStmt"})
          return noreturn_call?(object) if kind == "CallExpr"
          return false unless kind == "CompoundStmt"
          children = object["inner"]?.try(&.as_a?) || [] of JSON::Any
          children.last?.try { |child| terminates?(child) } || false
        end

        # Calls that do not return, so an `if (!guard) rb_raise(...)` protects
        # the statements after it just like an early return.
        NORETURN_CALLS = {"rb_raise", "rb_bug", "rb_fatal", "rb_exc_raise"}

        private def noreturn_call?(object : Hash(String, JSON::Any)) : Bool
          callee = object["inner"]?.try(&.as_a?).try(&.first?)
          name = callee.try { |child| referenced_name(child) }
          name ? NORETURN_CALLS.includes?(name) : false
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

        private def span(node : JSON::Any, fallback : String) : IR::SourceSpan?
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
