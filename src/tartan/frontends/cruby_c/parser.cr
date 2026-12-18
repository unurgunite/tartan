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
      module Parser
        extend self

        CLANG_ENV = "TARTAN_CLANG"
        CLANG     = "clang"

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
          includes.each { |dir| args << "-I#{dir}" }
          args << path
          args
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
          visit(body, name, path, calls, checks, accesses, findings, cutoffs, {} of String => String)
          LowFunction.new(name, params, calls, checks, accesses, findings, span(JSON::Any.new(node), path))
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
          guards : Hash(String, String),
        ) : Nil
          return unless object = node.as_h?
          kind = object["kind"]?.try(&.as_s?)
          case kind
          when "IfStmt"                                     then visit_if(object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          when "CallExpr"                                   then visit_call(object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          when "ForStmt", "WhileStmt", "DoStmt"             then visit_loop(object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          when "SwitchStmt", "GotoStmt", "IndirectGotoStmt" then visit_unsupported(node, object, function, path, calls, checks, accesses, findings, cutoffs, guards)
          else                                                   each_child(object) { |child| visit(child, function, path, calls, checks, accesses, findings, cutoffs, guards) }
          end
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
          guards : Hash(String, String),
        ) : Nil
          unsupported_cutoff(node, object, function, path, cutoffs)
          each_child(object) { |child| visit(child, function, path, calls, checks, accesses, findings, cutoffs, guards.dup) }
        end

        private def visit_loop(
          node : Hash(String, JSON::Any),
          function : String,
          path : String,
          calls : Array(LowCall),
          checks : Array(LowCheck),
          accesses : Array(LowFieldAccess),
          findings : Array(Finding),
          cutoffs : Array(IR::CutoffEvent),
          guards : Hash(String, String),
        ) : Nil
          children = node["inner"]?.try(&.as_a?) || [] of JSON::Any
          children.each do |child|
            next unless child.as_h?
            visit(child, function, path, calls, checks, accesses, findings, cutoffs, guards.dup)
          end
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
          guards : Hash(String, String),
        ) : Nil
          children = node["inner"]?.try(&.as_a?) || [] of JSON::Any
          condition = children[0]?
          condition.try { |child| visit(child, function, path, calls, checks, accesses, findings, cutoffs, guards) }
          guard = condition.try { |child| guard_for(child) }
          then_guards = guards.dup
          then_guards[guard[1]] = guard[0] if guard
          children[1]?.try { |child| visit(child, function, path, calls, checks, accesses, findings, cutoffs, then_guards) }
          children[2]?.try { |child| visit(child, function, path, calls, checks, accesses, findings, cutoffs, guards) }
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
          guards : Hash(String, String),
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
          guards : Hash(String, String),
        ) : Nil
          name = call.name
          if guard_name?(name)
            checks << LowCheck.new(name, call.variable, call.span)
            if variable = call.variable
              guards[variable] = name
            end
          elsif operation = access_name?(name)
            accesses << LowFieldAccess.new(operation, call.variable, call.span)
            record_unguarded(call, function, operation, findings, guards)
          end
        end

        private def record_unguarded(
          call : LowCall,
          function : String,
          operation : String,
          findings : Array(Finding),
          guards : Hash(String, String),
        ) : Nil
          return if call.variable && guards.has_key?(call.variable)
          findings << Finding.new(
            call.span.file, function, operation, call.variable, call.span,
            "#{operation} on #{call.variable || "an argument"} has no preceding RB_TYPE_P or Check_Type guard",
          )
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

        private def guard_for(node : JSON::Any) : {String, String}?
          object = node.as_h?
          return unless object
          name = if object["kind"]?.try(&.as_s?) == "CallExpr"
                   call_for(object, "")
                 end
          if name && guard_name?(name.name) && (variable = name.variable)
            return {name.name, variable}
          end
          object["inner"]?.try(&.as_a?).try &.each do |child|
            found = guard_for(child)
            return found if found
          end
          nil
        end

        GUARDS   = {"rb_type_p", "check_type", "RB_TYPE_P", "Check_Type"}
        ACCESSES = {
          "rarray_len"  => "RARRAY_LEN",
          "rarray_ptr"  => "RARRAY_PTR",
          "rstring_len" => "RSTRING_LEN",
          "rstring_ptr" => "RSTRING_PTR",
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
            loc = begin_node.try(&.[key]?).try(&.as_h?)
            line = loc.try(&.["line"]?).try(&.as_i?)
            col = loc.try(&.["col"]?).try(&.as_i?)
            next unless line && col
            file = loc.try(&.["file"]?).try(&.as_s?) || fallback
            return {file, line.to_i, col.to_i}
          end
          loc = node["loc"]?.try(&.as_h?)
          line = loc.try(&.["line"]?).try(&.as_i?)
          col = loc.try(&.["col"]?).try(&.as_i?)
          file = loc.try(&.["file"]?).try(&.as_s?) || fallback
          {file, (line || 1).to_i, (col || 1).to_i}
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
