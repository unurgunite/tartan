require "json"

require "./ir"
require "./contracts"
require "./frontends"

module Tartan
  # Checks call sites across a set of source files against imported declaration
  # signatures.  Argument types come from the frontends' inferred IR; the
  # comparison is a conservative structural subtype check, so an unknown
  # receiver or an inheritance question stays a cutoff instead of a guess.
  module Callers
    extend self

    class Error < Exception
    end

    private enum Match
      Pass
      Refuted
      Cutoff
    end

    # One checked argument.
    record ArgumentResult,
      index : Int32,
      actual : IR::Type,
      declared : IR::Type,
      status : String,
      detail : String? do
      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "index", @index
          json.field "actual", @actual.to_lean
          json.field "declared", @declared.to_lean
          json.field "status", @status
          json.field "detail", @detail if @detail
        end
      end
    end

    # One call site and its verdict.
    struct SiteResult
      getter file : String
      getter line : Int32
      getter column : Int32
      getter caller : String
      getter callee : String
      getter arity : Int32
      getter status : String
      getter reason : String?
      getter arguments : Array(ArgumentResult)

      def initialize(
        @file : String,
        @line : Int32,
        @column : Int32,
        @caller : String,
        @callee : String,
        @arity : Int32,
        @status : String,
        @reason : String? = nil,
        @arguments : Array(ArgumentResult) = [] of ArgumentResult,
      )
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "file", @file
          json.field "line", @line
          json.field "column", @column
          json.field "caller", @caller
          json.field "callee", @callee
          json.field "arity", @arity
          json.field "status", @status
          json.field "reason", @reason if @reason
          json.field "arguments" do
            json.array do
              @arguments.each(&.to_json(json))
            end
          end
        end
      end

      def to_text : String
        line = "#{@file}:#{@line}:#{@column}: #{@caller} -> #{@callee}: #{@status}"
        @reason ? "#{line} (#{@reason})" : line
      end
    end

    # The whole run, with deterministic ordering and summary counts.
    struct Report
      getter sites : Array(SiteResult)

      def initialize(@sites : Array(SiteResult))
      end

      def count(status : String) : Int32
        @sites.count { |site| site.status == status }
      end

      def exit_code : Int32
        count("refuted").positive? ? 1 : 0
      end

      def to_json : String
        JSON.build do |json|
          json.object do
            json.field "schema_version", 1
            json.field "call_sites" do
              json.array do
                @sites.each(&.to_json(json))
              end
            end
            json.field "summary" do
              json.object do
                json.field "proven", count("proven")
                json.field "refuted", count("refuted")
                json.field "cutoff", count("cutoff")
              end
            end
          end
        end
      end

      def to_text : String
        String.build do |io|
          @sites.each { |site| io << site.to_text << '\n' }
          io << "callers: " << count("proven") << " proven, " << count("refuted")
          io << " refuted, " << count("cutoff") << " cutoff" << '\n'
        end
      end
    end

    def analyze(paths : Array(String), declarations : Contracts::Declarations::Set) : Report
      files = collect_files(paths)
      sites = [] of Frontends::Syntax::CallSite
      files.each do |path|
        result = Frontends.translate_file(path, declarations)
        sites.concat(result.call_sites)
      end
      sites.sort! { |left, right| compare_sites(left, right) }
      Report.new(sites.map { |site| analyze_site(site, declarations) })
    end

    # The same check for call sites another frontend already collected, such as
    # the YARV bytecode translator.
    def analyze_call_sites(
      sites : Array(Frontends::Syntax::CallSite),
      declarations : Contracts::Declarations::Set,
    ) : Array(SiteResult)
      ordered = sites.sort { |left, right| compare_sites(left, right) }
      ordered.map { |site| analyze_site(site, declarations) }
    end

    private def collect_files(paths : Array(String)) : Array(String)
      files = [] of String
      paths.each do |path|
        if File.directory?(path)
          files.concat(Dir.glob(File.join(path, "**", "*.rb")))
          files.concat(Dir.glob(File.join(path, "**", "*.cr")))
        elsif File.file?(path)
          files << path
        else
          raise Error.new("no such source path: #{path}")
        end
      end
      files.sort!
      files.uniq!
      files
    end

    private def compare_sites(left : Frontends::Syntax::CallSite, right : Frontends::Syntax::CallSite) : Int32
      cmp = left.file <=> right.file
      return cmp unless cmp.zero?
      cmp = left.line <=> right.line
      return cmp unless cmp.zero?
      cmp = left.column <=> right.column
      return cmp unless cmp.zero?
      cmp = left.caller <=> right.caller
      return cmp unless cmp.zero?
      left.name <=> right.name
    end

    private def analyze_site(site : Frontends::Syntax::CallSite, declarations : Contracts::Declarations::Set) : SiteResult
      owner, class_method, cutoff = resolve_owner(site)
      if cutoff || owner.nil?
        return cutoff_site(site, site.name, cutoff || "receiver owner is unknown")
      end
      callee = callee_symbol(owner, site.name, class_method)
      signature = lookup_signature(declarations, owner, site.name, class_method)
      unless signature
        return cutoff_site(site, callee, "no declaration for #{callee}")
      end
      if problem = arity_problem(site, signature)
        return cutoff_site(site, callee, problem)
      end
      arguments = check_arguments(site, signature, owner)
      if block = check_block(site, signature, owner)
        arguments << block
      end
      aggregate_site(site, callee, arguments)
    end

    private def resolve_owner(site : Frontends::Syntax::CallSite) : Tuple(String?, Bool, String?)
      return {site.owner || "Object", site.class_method?, nil} if site.self_receiver?
      type = site.receiver_type
      return {nil, false, "receiver has no inferred type"} unless type
      owner_for(type.normalize)
    end

    private def owner_for(type : IR::Type) : Tuple(String?, Bool, String?)
      return {type.name, false, nil} if type.is_a?(IR::Type::Nominal)
      return {nil, false, "receiver type is untyped, so the target is ambiguous"} if type.is_a?(IR::Type::Top)
      return {nil, false, "receiver type is a union, so the target is ambiguous"} if type.is_a?(IR::Type::Union)
      if owner = primitive_owner(type)
        return {owner, false, nil}
      end
      {nil, false, "receiver type #{type.to_lean} is not a nominal type"}
    end

    private def primitive_owner(type : IR::Type) : String?
      if type.is_a?(IR::Type::IntTy)
        "Integer"
      elsif type.is_a?(IR::Type::FloatTy)
        "Float"
      elsif type.is_a?(IR::Type::StringTy)
        "String"
      elsif type.is_a?(IR::Type::BoolTy)
        "Bool"
      elsif type.is_a?(IR::Type::SymbolTy)
        "Symbol"
      elsif type.is_a?(IR::Type::NilTy)
        "Nil"
      end
    end

    private def callee_symbol(owner : String, name : String, class_method : Bool) : String
      class_method ? "#{owner}.#{name}" : "#{owner}##{name}"
    end

    private def lookup_signature(
      declarations : Contracts::Declarations::Set,
      owner : String,
      name : String,
      class_method : Bool,
    ) : Contracts::Declarations::Signature?
      declarations.lookup(owner, name, class_method) ||
        (owner == "Object" ? declarations.lookup(nil, name, class_method) : nil)
    end

    private def arity_problem(site : Frontends::Syntax::CallSite, signature : Contracts::Declarations::Signature) : String?
      if signature.params.any? { |param| param.kind.keyword? || param.kind.keyword_rest? }
        return "keyword parameters are not checked"
      end
      positional = positional_params(signature)
      required = positional.count(&.kind.required?)
      optional = positional.count(&.kind.optional?)
      rest = positional.any?(&.kind.rest?)
      if site.args.size < required || (!rest && site.args.size > required + optional)
        expected = rest ? "#{required}..any" : "#{required}..#{required + optional}"
        return "call passes #{site.args.size} positional arguments, declaration expects #{expected}"
      end
      if site.block? && signature.params.any?(&.kind.block?)
        return "block arguments are not checked"
      end
      nil
    end

    private def positional_params(signature : Contracts::Declarations::Signature) : Array(Contracts::Declarations::Parameter)
      signature.params.reject { |param| param.kind.keyword? || param.kind.keyword_rest? || param.kind.block? }
    end

    private def check_arguments(
      site : Frontends::Syntax::CallSite,
      signature : Contracts::Declarations::Signature,
      owner : String,
    ) : Array(ArgumentResult)
      positional = positional_params(signature)
      site.args.map_with_index do |actual, index|
        param = positional[index]? || rest_param(positional)
        unless param
          next ArgumentResult.new(index, actual, IR::Type::Top.new, "cutoff", "no declared parameter at position #{index}")
        end
        declared = resolve_declared_self(param.type, owner)
        match = check_type(actual, declared)
        ArgumentResult.new(index, actual, declared, status_name(match), argument_detail(index, actual, declared, match))
      end
    end

    private def rest_param(positional : Array(Contracts::Declarations::Parameter)) : Contracts::Declarations::Parameter?
      last = positional.last?
      last if last.try(&.kind.rest?)
    end

    private def resolve_declared_self(type : IR::Type, owner : String) : IR::Type
      return IR::Type::Nominal.new(owner) if type.is_a?(IR::Type::SelfTy)
      return resolve_nominal_self(type.as(IR::Type::Nominal), owner) if type.is_a?(IR::Type::Nominal)
      return resolve_union_self(type.as(IR::Type::Union), owner) if type.is_a?(IR::Type::Union)
      return resolve_tuple_self(type.as(IR::Type::Tuple), owner) if type.is_a?(IR::Type::Tuple)
      return resolve_proc_self(type.as(IR::Type::Proc), owner) if type.is_a?(IR::Type::Proc)
      type
    end

    private def resolve_nominal_self(nominal : IR::Type::Nominal, owner : String) : IR::Type
      return nominal if nominal.args.empty?
      args = [] of IR::Type
      nominal.args.each { |arg| args << resolve_declared_self(arg, owner) }
      IR::Type::Nominal.new(nominal.name, args)
    end

    private def resolve_union_self(union : IR::Type::Union, owner : String) : IR::Type
      members = [] of IR::Type
      union.members.each { |member| members << resolve_declared_self(member, owner) }
      IR::Type::Union.new(members).normalize
    end

    private def resolve_tuple_self(tuple : IR::Type::Tuple, owner : String) : IR::Type
      elems = [] of IR::Type
      tuple.elems.each { |elem| elems << resolve_declared_self(elem, owner) }
      IR::Type::Tuple.new(elems)
    end

    private def resolve_proc_self(proc : IR::Type::Proc, owner : String) : IR::Type
      params = [] of IR::Type
      proc.params.each { |param| params << resolve_declared_self(param, owner) }
      IR::Type::Proc.new(params, resolve_declared_self(proc.ret, owner))
    end

    private def check_block(
      site : Frontends::Syntax::CallSite,
      signature : Contracts::Declarations::Signature,
      owner : String,
    ) : ArgumentResult?
      declared = signature.block
      index = site.args.size
      unless declared
        return unless site.block?
        actual = site.block_type || IR::Type::Proc.new([] of IR::Type, IR::Type::Top.new)
        return ArgumentResult.new(index, actual, IR::Type::NilTy.new, "refuted",
          "block argument: declaration accepts no block")
      end
      resolved = resolve_declared_self(declared, owner)
      site.block? ? check_present_block(site, resolved, index) : check_missing_block(resolved, index)
    end

    private def check_present_block(
      site : Frontends::Syntax::CallSite,
      resolved : IR::Type,
      index : Int32,
    ) : ArgumentResult
      actual = site.block_type
      unless actual
        return ArgumentResult.new(index, IR::Type::Proc.new([] of IR::Type, IR::Type::Top.new), resolved, "cutoff",
          "block argument: block type is unknown")
      end
      match = check_type(actual, resolved)
      ArgumentResult.new(index, actual, resolved, status_name(match), block_detail(actual, resolved, match))
    end

    private def check_missing_block(resolved : IR::Type, index : Int32) : ArgumentResult
      actual = IR::Type::NilTy.new
      match = check_type(actual, resolved)
      ArgumentResult.new(index, actual, resolved, status_name(match), block_detail(actual, resolved, match))
    end

    private def block_detail(actual : IR::Type, declared : IR::Type, match : Match) : String?
      case match
      when Match::Pass
        nil
      when Match::Refuted
        detail = "block argument: #{actual.to_lean} is not #{declared.to_lean}"
        value = witness(actual)
        value ? "#{detail} (witness #{value})" : detail
      else
        "block argument: cannot decide #{actual.to_lean} against #{declared.to_lean}"
      end
    end

    private def aggregate_site(
      site : Frontends::Syntax::CallSite,
      callee : String,
      arguments : Array(ArgumentResult),
    ) : SiteResult
      refuted = arguments.find { |argument| argument.status == "refuted" }
      cutoff = arguments.find { |argument| argument.status == "cutoff" }
      status = if refuted
                 "refuted"
               elsif cutoff
                 "cutoff"
               else
                 "proven"
               end
      reason = refuted.try(&.detail) || cutoff.try(&.detail)
      SiteResult.new(site.file, site.line, site.column, site.caller, callee, site.args.size, status, reason, arguments)
    end

    private def cutoff_site(site : Frontends::Syntax::CallSite, callee : String, reason : String) : SiteResult
      SiteResult.new(site.file, site.line, site.column, site.caller, callee, site.args.size, "cutoff", reason)
    end

    private def status_name(match : Match) : String
      case match
      when Match::Pass    then "proven"
      when Match::Refuted then "refuted"
      else                     "cutoff"
      end
    end

    private def argument_detail(index : Int32, actual : IR::Type, declared : IR::Type, match : Match) : String?
      case match
      when Match::Pass
        nil
      when Match::Refuted
        detail = "argument #{index}: #{actual.to_lean} is not #{declared.to_lean}"
        value = witness(actual)
        value ? "#{detail} (witness #{value})" : detail
      else
        "argument #{index}: cannot decide #{actual.to_lean} against #{declared.to_lean}"
      end
    end

    private def witness(type : IR::Type) : String?
      resolved = type.normalize
      return "nil" if resolved.is_a?(IR::Type::NilTy)
      return "true" if resolved.is_a?(IR::Type::BoolTy)
      return "0" if resolved.is_a?(IR::Type::IntTy)
      return "0.0" if resolved.is_a?(IR::Type::FloatTy)
      return %("") if resolved.is_a?(IR::Type::StringTy)
      return ":example" if resolved.is_a?(IR::Type::SymbolTy)
      return witness(resolved.members.first) if resolved.is_a?(IR::Type::Union)
      nil
    end

    private def primitive?(type : IR::Type) : Bool
      type.is_a?(IR::Type::NilTy) || type.is_a?(IR::Type::BoolTy) ||
        type.is_a?(IR::Type::IntTy) || type.is_a?(IR::Type::FloatTy) ||
        type.is_a?(IR::Type::StringTy) || type.is_a?(IR::Type::SymbolTy)
    end

    private def check_type(actual : IR::Type, declared : IR::Type) : Match
      a = actual.normalize
      d = declared.normalize
      return Match::Pass if a.to_lean == d.to_lean
      return Match::Pass if d.is_a?(IR::Type::Top) || a.is_a?(IR::Type::Bot)
      return Match::Pass if object_nominal?(d)
      return Match::Cutoff if a.is_a?(IR::Type::Top) || a.is_a?(IR::Type::SelfTy) || d.is_a?(IR::Type::SelfTy)
      return Match::Cutoff if object_nominal?(a)
      if result = check_actual_union(a, d)
        return result
      end
      if result = check_declared_union(a, d)
        return result
      end
      if result = check_intersections(a, d)
        return result
      end
      check_structural(a, d)
    end

    # RBS spells the untyped root class `Object` (or `BasicObject`); the type
    # parser keeps it as a nominal because it cannot tell a class from a typo.
    # For call-site checking it means any value, the same as `untyped`.
    private def object_nominal?(type : IR::Type) : Bool
      type.is_a?(IR::Type::Nominal) && (type.name == "Object" || type.name == "BasicObject")
    end

    private def check_actual_union(a : IR::Type, d : IR::Type) : Match?
      return unless a.is_a?(IR::Type::Union)
      if a.members.any?(IR::Type::NilTy) && !admits_nil?(d) && non_nil_conforms?(a, d)
        return Match::Cutoff
      end
      aggregate(a.members.map { |member| check_type(member, d) })
    end

    # The frontend does not narrow after an early return, so a call guarded by
    # `return if x.nil?` still sees `nil | T` in the argument.  When the
    # non-nil members are not themselves refuted, the nil member is a lost
    # narrowing, not a witnessed disagreement, and the site is a cutoff.
    private def non_nil_conforms?(a : IR::Type, d : IR::Type) : Bool
      non_nil = a.members.reject(IR::Type::NilTy)
      return false if non_nil.empty?
      non_nil.none? { |member| check_type(member, d) == Match::Refuted }
    end

    private def admits_nil?(d : IR::Type) : Bool
      normalized = d.normalize
      return true if normalized.is_a?(IR::Type::NilTy) || normalized.is_a?(IR::Type::Top)
      normalized.is_a?(IR::Type::Union) && normalized.members.any?(IR::Type::NilTy)
    end

    private def check_declared_union(a : IR::Type, d : IR::Type) : Match?
      return unless d.is_a?(IR::Type::Union)
      statuses = d.members.map { |member| check_type(a, member) }
      return Match::Pass if statuses.includes?(Match::Pass)
      return Match::Refuted if statuses.all?(Match::Refuted)
      Match::Cutoff
    end

    private def check_intersections(a : IR::Type, d : IR::Type) : Match?
      if a.is_a?(IR::Type::Intersection)
        return any_member_passes(a.members.map { |member| check_type(member, d) })
      end
      return unless d.is_a?(IR::Type::Intersection)
      aggregate(d.members.map { |member| check_type(a, member) })
    end

    private def any_member_passes(statuses : Array(Match)) : Match
      return Match::Pass if statuses.includes?(Match::Pass)
      return Match::Refuted if statuses.all?(Match::Refuted)
      Match::Cutoff
    end

    private def aggregate(statuses : Array(Match)) : Match
      return Match::Refuted if statuses.includes?(Match::Refuted)
      return Match::Cutoff if statuses.includes?(Match::Cutoff)
      Match::Pass
    end

    private def check_structural(a : IR::Type, d : IR::Type) : Match
      return check_nominal(a, d) if a.is_a?(IR::Type::Nominal) && d.is_a?(IR::Type::Nominal)
      return check_tuple(a, d) if a.is_a?(IR::Type::Tuple) && d.is_a?(IR::Type::Tuple)
      return check_proc(a, d) if a.is_a?(IR::Type::Proc) && d.is_a?(IR::Type::Proc)
      return Match::Refuted if primitive?(a) || primitive?(d)
      return Match::Refuted if a.is_a?(IR::Type::Tuple) || d.is_a?(IR::Type::Tuple)
      Match::Cutoff
    end

    private def check_nominal(a : IR::Type, d : IR::Type) : Match
      a = a.as(IR::Type::Nominal)
      d = d.as(IR::Type::Nominal)
      return Match::Cutoff unless a.name == d.name
      return Match::Pass if d.args.empty?
      return Match::Cutoff if a.args.empty?
      return Match::Cutoff unless a.args.size == d.args.size
      aggregate(a.args.zip(d.args).map { |left, right| check_type(left, right) })
    end

    private def check_tuple(a : IR::Type, d : IR::Type) : Match
      a = a.as(IR::Type::Tuple)
      d = d.as(IR::Type::Tuple)
      return Match::Refuted unless a.elems.size == d.elems.size
      aggregate(a.elems.zip(d.elems).map { |left, right| check_type(left, right) })
    end

    private def check_proc(a : IR::Type, d : IR::Type) : Match
      a = a.as(IR::Type::Proc)
      d = d.as(IR::Type::Proc)
      return Match::Refuted unless a.params.size == d.params.size
      params = a.params.zip(d.params).map { |left, right| check_type(right, left) }
      aggregate(params + [check_type(a.ret, d.ret)])
    end
  end
end
