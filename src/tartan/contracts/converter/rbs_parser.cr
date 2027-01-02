module Tartan
  module Contracts
    module Converter
      # Walks RBS declarations and records one signature per `def` it can
      # express.  Class and module blocks provide the owner; method overloads
      # and unfamiliar type syntax become diagnostics rather than untyped
      # signatures, while block clauses are kept as the signature's block type.
      class RbsParser
        def initialize(@context : Context)
        end

        def parse(source : String) : Nil
          blocks = [] of Bool
          owners = [] of String
          lines = source.lines
          index = 0
          while index < lines.size
            index = step(lines, index, blocks, owners)
          end
        end

        private def step(lines : Array(String), index : Int32, blocks : Array(Bool), owners : Array(String)) : Int32
          text = strip_comment(lines[index]).strip
          return index + 1 if text.empty?
          if text == "end"
            owners.pop if blocks.pop?
            return index + 1
          end
          if owner = container_name(text)
            blocks << true
            owners << qualify(owners.last?, owner)
            return index + 1
          end
          if text == "interface" || text.starts_with?("interface ")
            blocks << false
            return index + 1
          end
          if text.starts_with?("def ")
            return index + 1 unless blocks.empty? || blocks.last
            return parse_def_line(lines, index, owners.last?)
          end
          index + 1
        end

        private def container_name(text : String) : String?
          match = /\A(?:class|module)\s+(::)?([A-Za-z_][A-Za-z0-9_:]*)/.match(text)
          return unless match
          match[1]? ? "::#{match[2]}" : match[2]
        end

        private def qualify(parent : String?, name : String) : String
          return name.lstrip(':') if name.starts_with?("::")
          return name if parent.nil? || name.empty?
          "#{parent}::#{name}"
        end

        private def parse_def_line(lines : Array(String), index : Int32, owner : String?) : Int32
          number = index + 1
          text = strip_comment(lines[index]).strip
          if overloaded?(lines, index + 1)
            @context.add_diagnostic(number, "method overloads are not supported")
            return skip_overloads(lines, index + 1)
          end
          match = /\Adef\s+(self\?\.|self\.)?([A-Za-z_][A-Za-z0-9_!?=]*)\s*:\s*(.+)\z/.match(text)
          unless match
            @context.add_diagnostic(number, "unsupported RBS method declaration")
            return index + 1
          end
          return diagnose_top_level(number, index) if owner.nil?
          read_def_signature(owner, match, number)
          index + 1
        end

        private def diagnose_top_level(number : Int32, index : Int32) : Int32
          @context.add_diagnostic(number, "top-level def is not valid RBS; declare it under class Object")
          index + 1
        end

        private def read_def_signature(owner : String, match : Regex::MatchData, number : Int32) : Nil
          params, return_type, block = read_signature(match[3], number)
          symbols = @context.symbols
          resolved_params = params.map do |param|
            Declarations::Parameter.new(param.name, symbols.resolve(param.type, owner), param.kind)
          end
          resolved_return = symbols.resolve(return_type, owner)
          resolved_block = block.try { |type| symbols.resolve(type, owner) }
          add_signatures(owner, match[2], match[1]?, resolved_params, resolved_return, resolved_block, number)
        rescue ex : Unsupported | Contracts::Error
          @context.add_diagnostic(number, ex.message || "unsupported RBS signature")
        end

        private def read_signature(text : String, line : Int32) : Tuple(Array(Declarations::Parameter), IR::Type, IR::Type?)
          arrow = TypeReader.find_top(text, "->")
          raise Unsupported.new("method signature has no return arrow") unless arrow
          params_text = text[0, arrow].strip
          return_text = text[(arrow + 2)..].strip
          params, block = read_params(params_text, line)
          if repeated = repeated_parameter(params)
            raise Unsupported.new("parameter #{repeated} is repeated")
          end
          {params, TypeReader.read_rbs(return_text), block}
        end

        private def read_params(text : String, _line : Int32) : Tuple(Array(Declarations::Parameter), IR::Type?)
          inner, rest = parentheses_parts(text)
          block = read_block_clause(rest)
          return {[] of Declarations::Parameter, block} if inner.strip.empty?
          params = [] of Declarations::Parameter
          TypeReader.split_top(inner, ',').each_with_index do |token, index|
            next if token.empty?
            params << read_param(token, index)
          end
          {params, block}
        end

        private def parentheses_parts(text : String) : Tuple(String, String)
          text = text.strip
          unless text.starts_with?('(')
            raise Unsupported.new("method parameters are not parenthesized")
          end
          depth = 0
          text.each_char_with_index do |char, index|
            depth += 1 if char == '('
            depth -= 1 if char == ')'
            if depth.zero?
              inner = text[1, index - 1]
              rest = index + 1 < text.size ? text[(index + 1)..] : ""
              return {inner, rest}
            end
          end
          raise Unsupported.new("unbalanced parentheses in parameters")
        end

        # A method block clause follows the parameter list: `{ (T) -> U }`, or
        # `?{ ... }` when the block is optional.  The block is yielded rather
        # than passed positionally, so it stays on the signature as its own
        # type instead of becoming a parameter.
        private def read_block_clause(rest : String) : IR::Type?
          text = rest.strip
          return if text.empty?
          if text.starts_with?('{')
            return TypeReader.read_rbs(text)
          end
          if text.starts_with?("?{")
            block = TypeReader.read_rbs(text[1..])
            return IR::Type::Union.new([block, IR::Type::NilTy.new]).normalize
          end
          raise Unsupported.new("block types are not supported")
        end

        private def read_param(token : String, index : Int32) : Declarations::Parameter
          kind, text = param_kind(token.strip)
          if colon = TypeReader.find_top_colon(text)
            if kind == Declarations::Kind::Required || kind == Declarations::Kind::Optional
              kind = Declarations::Kind::Keyword
            end
            return build_parameter(text[0, colon].strip, text[(colon + 1)..].strip, kind)
          end
          type_text, name = split_type_and_name(text)
          name = "arg#{index}" if name.empty?
          build_parameter(name, type_text, kind)
        end

        private def param_kind(text : String) : Tuple(Declarations::Kind, String)
          return {Declarations::Kind::Optional, text[1..].strip} if text.starts_with?('?')
          return {Declarations::Kind::KeywordRest, text[2..].strip} if text.starts_with?("**")
          return {Declarations::Kind::Rest, text[1..].strip} if text.starts_with?('*')
          return {Declarations::Kind::Block, text[1..].strip} if text.starts_with?('&')
          {Declarations::Kind::Required, text}
        end

        private def split_type_and_name(text : String) : Tuple(String, String)
          match = /\A(.+)\s+([A-Za-z_][A-Za-z0-9_]*)\z/.match(text)
          return {match[1].strip, match[2]} if match
          {text.strip, ""}
        end

        private def build_parameter(name : String, type_text : String, kind : Declarations::Kind) : Declarations::Parameter
          unless name.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
            raise Unsupported.new("unsupported RBS parameter name #{name.inspect}")
          end
          raise Unsupported.new("missing type for parameter #{name}") if type_text.empty?
          Declarations::Parameter.new(name, TypeReader.read_rbs(type_text), kind)
        end

        private def repeated_parameter(params : Array(Declarations::Parameter)) : String?
          seen = Set(String).new
          params.each do |param|
            return param.name unless seen.add?(param.name)
          end
          nil
        end

        private def add_signatures(
          owner : String,
          name : String,
          scope : String?,
          params : Array(Declarations::Parameter),
          return_type : IR::Type,
          block : IR::Type?,
          line : Int32,
        ) : Nil
          case scope
          when "self."
            @context.add_signature(Declarations::Signature.new(owner, name, true, params, return_type, block), line)
          when "self?."
            @context.add_signature(Declarations::Signature.new(owner, name, true, params, return_type, block), line)
            @context.add_signature(Declarations::Signature.new(owner, name, false, params, return_type, block), line)
          else
            @context.add_signature(Declarations::Signature.new(owner, name, false, params, return_type, block), line)
          end
        end

        private def overloaded?(lines : Array(String), start : Int32) : Bool
          index = start
          while index < lines.size
            text = strip_comment(lines[index]).strip
            if text.empty?
              index += 1
              next
            end
            return text.starts_with?('|')
          end
          false
        end

        private def skip_overloads(lines : Array(String), start : Int32) : Int32
          index = start
          while index < lines.size
            text = strip_comment(lines[index]).strip
            break unless text.empty? || text.starts_with?('|')
            index += 1
          end
          index
        end

        private def strip_comment(line : String) : String
          line.split('#', 2).first
        end
      end
    end
  end
end
