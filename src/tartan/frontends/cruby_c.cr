require "../ir"
require "./cruby_c/low_ir"
require "./cruby_c/parser"

module Tartan
  module Frontends
    # The CRuby C frontend.
    #
    # Clang's JSON AST is read by the parser, which turns a function body into
    # the small LowIR the audit needs. The audit is deliberately narrow: it
    # checks the type guard that CRuby requires before an array or string
    # payload access, and reports the source span of the access. Constructs it
    # does not model stay visible through the LowIR and are not claimed as
    # proved.
    module CrubyC
      extend self

      # The CRuby release the checked-in subset fixture is adapted from.
      CRUBY_VERSION = "3.4.5"

      # Audit one C file and return its functions plus missing-guard findings.
      def audit_file(
        path : String,
        includes : Array(String) = [] of String,
        declarations : Contracts::Declarations::Set? = nil,
      ) : Report
        file = Parser.parse(path, includes)
        link(file, declarations)
        findings = file.functions.flat_map(&.findings)
        Report.new([file], findings)
      end

      # Audit several files. A parse error is reported as a file-level cutoff
      # rather than aborting the other files.
      def audit(
        paths : Array(String),
        includes : Array(String) = [] of String,
        declarations : Contracts::Declarations::Set? = nil,
      ) : Report
        files = [] of LowFile
        findings = [] of Finding
        paths.each do |path|
          file = Parser.parse(path, includes)
          link(file, declarations)
          files << file
          findings.concat(file.functions.flat_map(&.findings))
        rescue ex : ParseError
          files << LowFile.new(path, [] of LowFunction, [
            IR::CutoffEvent.new(IR::CutoffReason::UnsupportedSyntax, File.basename(path), ex.message || "cannot parse C"),
          ])
        end
        Report.new(files, findings)
      end

      # Match a C function name to a declaration with no owner. A declaration
      # with an owner describes a Ruby method, not a C symbol, and is ignored.
      # The parameter count must agree, so a stale signature cannot shift types
      # onto the wrong C arguments.
      def link(file : LowFile, declarations : Contracts::Declarations::Set?) : Nil
        return unless declarations
        file.functions.each do |function|
          function.contract = signature_for(declarations, function)
        end
      end

      private def signature_for(
        declarations : Contracts::Declarations::Set,
        function : LowFunction,
      ) : Contracts::Declarations::Signature?
        signature = declarations.lookup(nil, function.name, false)
        return unless signature
        return unless signature.params.size == function.params.size
        signature
      end

      # Adapts the C audit to the shared frontend entry point. The audit does
      # not invent IR obligations: a function without a checked array or string
      # access contributes a method that returns `Top`, and every finding stays
      # in the cutoff stream so a verifier never sees it as proved.
      module Frontend
        extend self

        def translate_file(
          path : String,
          declarations : Contracts::Declarations::Set? = nil,
          globals : Hash(String, IR::Type)? = nil,
        ) : Syntax::Result
          translate(File.read(path), path, declarations: declarations, globals: globals)
        end

        def translate(
          source : String,
          path : String,
          declarations : Contracts::Declarations::Set? = nil,
          globals : Hash(String, IR::Type)? = nil,
        ) : Syntax::Result
          file = Parser.parse(path)
          Tartan::Frontends::CrubyC.link(file, declarations)
          methods = file.functions.map { |function| top_method(function) }
          cutoffs = file.functions.flat_map(&.findings).map { |finding| cutoff_for(finding) }
          cutoffs.concat(file.cutoffs)
          Syntax::Result.new(methods, cutoffs, [] of IR::CutoffEvent, 0, methods.size)
        end

        private def top_method(function : LowFunction) : IR::Method
          contract = function.contract
          params = function.params.map_with_index do |name, index|
            type = contract.try(&.params[index]?).try(&.type) || IR::Type::Top.new
            IR::Parameter.new(name, type)
          end
          return_type = contract.try(&.return_type) || IR::Type::Top.new
          IR::Method.new(
            function.name, params, return_type,
            IR::Literal.new(nil, IR::Type::Top.new), nil, function.span, [] of IR::Hypothesis,
          )
        end

        private def cutoff_for(finding : Finding) : IR::CutoffEvent
          IR::CutoffEvent.new(
            IR::CutoffReason::UnsupportedSyntax, finding.function, finding.message, finding.span,
          )
        end
      end
    end
  end
end
