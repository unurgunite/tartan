require "json"

require "../ir"
require "../callers"

require "./yarv/parser"
require "./yarv/translator"

module Tartan
  module Frontends
    # The YARV bytecode frontend, driven by `scripts/yarv_dump.rb`.
    #
    # The audit translates the straight-line subset into IR, validates it, and
    # checks each call site against declarations.  A missing declaration is a
    # cutoff; a type that contradicts a declaration is a refutation; a call
    # Ruby's `opt_*` fast path would miscompile is a candidate.
    module YARV
      extend self

      class Error < Exception
      end

      # The audit outcome for one or more dumps.
      class Report
        getter methods : Array(IR::Method)
        getter sites : Array(Callers::SiteResult)
        getter cutoffs : Array(IR::CutoffEvent)
        getter candidates : Array(Candidate)
        getter instructions : Int32
        getter files : Array(String)

        def initialize(
          @methods : Array(IR::Method),
          @sites : Array(Callers::SiteResult),
          @cutoffs : Array(IR::CutoffEvent),
          @candidates : Array(Candidate),
          @instructions : Int32 = 0,
          @files : Array(String) = [] of String,
        )
        end

        def refuted : Int32
          @sites.count { |site| site.status == "refuted" }
        end

        def proven : Int32
          @sites.count { |site| site.status == "proven" }
        end

        def cutoff : Int32
          @sites.count { |site| site.status == "cutoff" }
        end

        def candidates? : Bool
          !@candidates.empty?
        end

        def exit_code : Int32
          refuted.positive? || candidates? ? 1 : 0
        end

        # Folds another dump into this report, keeping the arrays sorted.
        def merge(other : Report) : Report
          Report.new(
            @methods + other.methods,
            (@sites + other.sites).sort { |left, right| compare_sites(left, right) },
            @cutoffs + other.cutoffs,
            @candidates + other.candidates,
            @instructions + other.instructions,
            (@files + other.files).uniq!,
          )
        end

        def to_text : String
          String.build do |io|
            @sites.each { |site| io << site.to_text << '\n' }
            @candidates.each do |candidate|
              io << candidate.file << ':' << candidate.line << ": " << candidate.function << ": " << candidate.message << '\n'
              io << "  repro: " << candidate.repro << '\n'
            end
            @cutoffs.each do |cutoff|
              io << cutoff.span.try(&.to_s) << ' ' if cutoff.span
              io << "cutoff: " << cutoff.symbol << ": " << cutoff.message << '\n'
            end
            io << "No YARV audit candidates.\n" if @candidates.empty? && refuted.zero?
            io << "yarv-audit: " << @methods.size << " methods, " << proven << " proven, "
            io << refuted << " refuted, " << cutoff << " cutoff, " << @candidates.size << " candidates, "
            io << @cutoffs.size << " method cutoffs, " << @instructions << " instructions\n"
          end
        end

        def to_json : String
          JSON.build { |json| write_json(json) }
        end

        private def write_json(json : JSON::Builder) : Nil
          json.object do
            json.field "version", 1
            write_files(json)
            write_methods(json)
            write_sites(json)
            write_cutoffs(json)
            write_candidates(json)
            write_summary(json)
          end
        end

        private def write_files(json : JSON::Builder) : Nil
          json.field "files" do
            json.array { @files.each { |file| json.string(file) } }
          end
        end

        private def write_methods(json : JSON::Builder) : Nil
          json.field "methods" do
            json.array { @methods.each { |method| write_method(json, method) } }
          end
        end

        private def write_sites(json : JSON::Builder) : Nil
          json.field "call_sites" do
            json.array { @sites.each(&.to_json(json)) }
          end
        end

        private def write_cutoffs(json : JSON::Builder) : Nil
          json.field "cutoffs" do
            json.array { @cutoffs.each(&.to_json(json)) }
          end
        end

        private def write_candidates(json : JSON::Builder) : Nil
          json.field "candidates" do
            json.array { @candidates.each(&.to_json(json)) }
          end
        end

        private def write_summary(json : JSON::Builder) : Nil
          json.field "summary" do
            json.object do
              json.field "methods", @methods.size
              json.field "proven", proven
              json.field "refuted", refuted
              json.field "cutoff", cutoff
              json.field "candidates", @candidates.size
              json.field "method_cutoffs", @cutoffs.size
              json.field "instructions", @instructions
            end
          end
        end

        private def write_method(json : JSON::Builder, method : IR::Method) : Nil
          json.object do
            json.field "symbol", method.symbol
            json.field "owner", method.owner
            json.field "name", method.name
            json.field "return_type", method.return_type.to_lean
            json.field "body_type", method.inferred_return_type.to_lean
            json.field "validated", true
          end
        end

        private def compare_sites(left : Callers::SiteResult, right : Callers::SiteResult) : Int32
          cmp = left.file <=> right.file
          return cmp unless cmp.zero?
          cmp = left.line <=> right.line
          return cmp unless cmp.zero?
          left.caller <=> right.caller
        end
      end

      module Audit
        extend self

        # The Ruby helper that writes the flattened dump.
        def script_path : String
          override = ENV["TARTAN_YARV_DUMP"]?
          return override if override
          ["scripts/yarv_dump.rb", File.expand_path("../../../scripts/yarv_dump.rb", __DIR__)].each do |candidate|
            return candidate if File.file?(candidate)
          end
          "scripts/yarv_dump.rb"
        end

        def ruby_path : String
          ENV["RUBY"]? || Process.find_executable("ruby") || raise Error.new("ruby is not on PATH")
        end

        def audit_file(path : String, declarations : Contracts::Declarations::Set?) : Report
          raise Error.new("no such file: #{path}") unless File.file?(path)
          output = IO::Memory.new
          error = IO::Memory.new
          status = Process.run(ruby_path, [script_path, path], output: output, error: error)
          unless status.success?
            raise Error.new("#{path}: yarv_dump failed: #{error.to_s.strip}")
          end
          audit_text(output.to_s, path, declarations)
        end

        def audit_dump(dump_path : String, declarations : Contracts::Declarations::Set?) : Report
          raise Error.new("no such dump: #{dump_path}") unless File.file?(dump_path)
          audit_text(File.read(dump_path), dump_path, declarations)
        end

        def audit_text(text : String, origin : String, declarations : Contracts::Declarations::Set?) : Report
          document = Parser.parse(text, origin)
          translator = Translator.new(document, declarations)
          translator.translate
          set = declarations || Contracts::Declarations::Set.new("yarv", "0", [] of Contracts::Declarations::Signature)
          sites = Callers.analyze_call_sites(translator.call_sites, set) + translator.manual_sites
          sites.sort! { |left, right| compare_sites(left, right) }
          Report.new(
            translator.methods,
            sites,
            translator.cutoffs,
            translator.candidates,
            translator.instructions,
            [document.path],
          )
        end

        private def compare_sites(left : Callers::SiteResult, right : Callers::SiteResult) : Int32
          cmp = left.file <=> right.file
          return cmp unless cmp.zero?
          cmp = left.line <=> right.line
          return cmp unless cmp.zero?
          left.caller <=> right.caller
        end
      end

      def audit_file(path : String, declarations : Contracts::Declarations::Set?) : Report
        Audit.audit_file(path, declarations)
      end

      def audit_dump(dump_path : String, declarations : Contracts::Declarations::Set?) : Report
        Audit.audit_dump(dump_path, declarations)
      end
    end
  end
end
