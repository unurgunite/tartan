module Tartan
  module Contracts
    module Converter
      # One entry inside a Sorbet `params(...)` call.
      record SorbetParam, name : String, type : IR::Type

      # One parsed Sorbet `sig { ... }` block, before the `def` line supplies
      # the parameter kinds.
      record SorbetSignature, params : Array(SorbetParam), return_type : IR::Type

      # One parameter as written on the Ruby `def` line.
      record DefParam, name : String, kind : Declarations::Kind

      # Walks Sorbet RBI files.  A `sig` block supplies parameter and return
      # types, while the following `def` line supplies parameter names and
      # kinds; a signature missing a parameter or using a type the document
      # cannot express becomes a diagnostic instead of an untyped declaration.
      class RbiParser
        def initialize(@context : Context)
        end

        def parse(source : String) : Nil
          blocks = [] of Symbol
          owners = [] of String
          pending : SorbetSignature? = nil
          lines = source.lines
          index = 0
          while index < lines.size
            index, pending = step(lines, index, blocks, owners, pending)
          end
        end

        private def step(
          lines : Array(String),
          index : Int32,
          blocks : Array(Symbol),
          owners : Array(String),
          pending : SorbetSignature?,
        ) : Tuple(Int32, SorbetSignature?)
          text = strip_comment(lines[index]).strip
          return {index + 1, pending} if text.empty?
          return {index + 1, nil} if text == "end" && pop_block(blocks, owners)
          return read_sig_block(lines, index, pending) if text.starts_with?("sig")
          if owner = container_name(text)
            push_container(blocks, owners, owner)
            return {index + 1, nil}
          end
          return read_def(text, blocks, owners.last?, index, pending) if text.starts_with?("def ")
          blocks << :other if line_opens_block?(text)
          {index + 1, pending}
        end

        private def push_container(blocks : Array(Symbol), owners : Array(String), owner : String) : Nil
          blocks << :container
          owners << qualify(owners.last?, owner)
        end

        private def read_def(
          text : String,
          blocks : Array(Symbol),
          owner : String?,
          index : Int32,
          pending : SorbetSignature?,
        ) : Tuple(Int32, SorbetSignature?)
          parse_def_line(text, owner, index + 1, pending)
          blocks << :def unless inline_end?(text)
          {index + 1, nil}
        end

        private def pop_block(blocks : Array(Symbol), owners : Array(String)) : Bool
          kind = blocks.pop?
          owners.pop if kind == :container
          kind.nil? || kind == :container || kind == :def || kind == :other
        end

        private def read_sig_block(
          lines : Array(String),
          index : Int32,
          pending : SorbetSignature?,
        ) : Tuple(Int32, SorbetSignature?)
          sig_text, next_index = collect_sig(lines, index)
          {next_index, parse_sig_safely(sig_text, index + 1)}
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

        private def collect_sig(lines : Array(String), index : Int32) : Tuple(String, Int32)
          first = strip_comment(lines[index]).strip
          if first.starts_with?("sig") && first[3..].lstrip.starts_with?('{')
            collect_braced(lines, index, first)
          elsif first.starts_with?("sig") && first[3..].lstrip.starts_with?("do")
            collect_do(lines, index)
          else
            {first, index + 1}
          end
        end

        private def collect_braced(lines : Array(String), index : Int32, first : String) : Tuple(String, Int32)
          depth = brace_delta(first)
          cursor = index + 1
          text = String.build do |io|
            io << first
            while depth > 0 && cursor < lines.size
              io << ' ' << strip_comment(lines[cursor]).strip
              depth += brace_delta(lines[cursor])
              cursor += 1
            end
          end
          {text, cursor}
        end

        private def collect_do(lines : Array(String), index : Int32) : Tuple(String, Int32)
          cursor = index + 1
          text = String.build do |io|
            io << strip_comment(lines[index]).strip
            while cursor < lines.size
              line = strip_comment(lines[cursor]).strip
              io << ' ' << line
              cursor += 1
              break if line == "end"
            end
          end
          {text, cursor}
        end

        private def brace_delta(line : String) : Int32
          depth = 0
          line.each_char do |char|
            depth += 1 if char == '{'
            depth -= 1 if char == '}'
          end
          depth
        end

        private def parse_sig_safely(text : String, line : Int32) : SorbetSignature?
          parse_sig(text)
        rescue ex : Unsupported | Contracts::Error
          @context.add_diagnostic(line, ex.message || "unsupported sig")
          nil
        end

        private def parse_sig(text : String) : SorbetSignature
          content = sig_content(text)
          params = read_sig_params(content)
          return_type = read_sig_return(content)
          SorbetSignature.new(params, return_type)
        end

        private def sig_content(text : String) : String
          rest = text.strip
          unless rest.starts_with?("sig")
            raise Unsupported.new("sig block must start with sig")
          end
          rest = rest[3..].strip
          if rest.starts_with?('{') && rest.ends_with?('}')
            return rest[1..-2].strip
          end
          if rest.starts_with?("do")
            rest = rest[2..].strip
            rest = rest.sub(/\s*end\z/, "").strip
            return rest
          end
          raise Unsupported.new("unsupported sig block syntax")
        end

        private def read_sig_params(content : String) : Array(SorbetParam)
          inner = call_inner(content, "params")
          return [] of SorbetParam if inner.nil?
          return [] of SorbetParam if inner.strip.empty?
          params = [] of SorbetParam
          TypeReader.split_top(inner, ',').each do |token|
            params << read_sig_param(token)
          end
          params
        end

        private def read_sig_param(token : String) : SorbetParam
          colon = TypeReader.find_top_colon(token)
          unless colon
            raise Unsupported.new("sig parameter #{token.strip.inspect} must be name: Type")
          end
          name = token[0, colon].strip
          raise Unsupported.new("sig parameter has an empty name") if name.empty?
          type_text = token[(colon + 1)..].strip
          raise Unsupported.new("sig parameter #{name} has an empty type") if type_text.empty?
          SorbetParam.new(name, TypeReader.read_sorbet(type_text))
        end

        private def read_sig_return(content : String) : IR::Type
          inner = call_inner(content, "returns")
          return TypeReader.read_sorbet(inner) if inner
          if content.strip == "void" || content.matches?(/\.\s*void\b/)
            return IR::Type::Top.new
          end
          raise Unsupported.new("sig block has no return type")
        end

        private def call_inner(content : String, name : String) : String?
          match = name == "params" ? /\bparams\s*\(/.match(content) : /\breturns\s*\(/.match(content)
          return unless match
          open = match.end - 1
          close = matching_close(content, open)
          raise Unsupported.new("unbalanced parentheses in #{name}(...)") unless close
          content[(open + 1)...close]
        end

        private def matching_close(text : String, open : Int32) : Int32?
          depth = 0
          index = open
          while index < text.size
            char = text[index]
            depth += 1 if char == '('
            depth -= 1 if char == ')'
            return index if depth.zero? && index > open
            index += 1
          end
          nil
        end

        private def parse_def_line(text : String, owner : String?, line : Int32, pending : SorbetSignature?) : Nil
          match = /\A(?:private\s+|protected\s+|public\s+)?def\s+(self\.)?([A-Za-z_][A-Za-z0-9_!?=]*)\s*(.*)\z/.match(text)
          return unless match
          return unless signature = pending
          begin
            add_method(owner, match[2], !match[1]?.nil?, match[3], signature, line)
          rescue ex : Unsupported | Contracts::Error
            @context.add_diagnostic(line, ex.message || "unsupported method declaration")
          end
        end

        private def add_method(
          owner : String?,
          name : String,
          class_method : Bool,
          args_text : String,
          signature : SorbetSignature,
          line : Int32,
        ) : Nil
          def_params = read_def_params(args_text)
          params = merge_params(def_params, signature, name)
          @context.add_signature(Declarations::Signature.new(owner, name, class_method, params, signature.return_type), line)
        end

        private def merge_params(def_params : Array(DefParam), signature : SorbetSignature, method : String) : Array(Declarations::Parameter)
          by_name = {} of String => SorbetParam
          signature.params.each do |param|
            raise Unsupported.new("sig for #{method} repeats parameter #{param.name}") if by_name.has_key?(param.name)
            by_name[param.name] = param
          end
          params = [] of Declarations::Parameter
          def_params.each do |definition|
            sig_param = by_name.delete(definition.name)
            unless sig_param
              raise Unsupported.new("method #{method} parameter #{definition.name} has no sig type")
            end
            params << Declarations::Parameter.new(definition.name, sig_param.type, definition.kind)
          end
          unless by_name.empty?
            extra = by_name.keys.first
            raise Unsupported.new("sig parameter #{extra} is not a parameter of #{method}")
          end
          params
        end

        private def read_def_params(args_text : String) : Array(DefParam)
          inner = args_inner(args_text)
          return [] of DefParam if inner.strip.empty?
          params = [] of DefParam
          TypeReader.split_top(inner, ',').each do |token|
            next if token.strip.empty?
            params << read_def_param(token)
          end
          params
        end

        private def args_inner(args_text : String) : String
          text = strip_comment(args_text).strip
          return "" if text.empty? || text.starts_with?(';') || text.starts_with?('=')
          if text.starts_with?('(')
            close = matching_close(text, 0)
            raise Unsupported.new("unbalanced parentheses in method parameters") unless close
            return text[1...close]
          end
          text.split(';', 2).first.strip
        end

        private def read_def_param(token : String) : DefParam
          kind, text = def_param_kind(token.strip)
          match = /\A([A-Za-z_][A-Za-z0-9_]*)/.match(text)
          unless match
            raise Unsupported.new("unsupported method parameter #{token.inspect}")
          end
          DefParam.new(match[1], kind)
        end

        private def def_param_kind(text : String) : Tuple(Declarations::Kind, String)
          return {Declarations::Kind::KeywordRest, text[2..].strip} if text.starts_with?("**")
          return {Declarations::Kind::Rest, text[1..].strip} if text.starts_with?('*')
          return {Declarations::Kind::Block, text[1..].strip} if text.starts_with?('&')
          if colon = TypeReader.find_top_colon(text)
            return {Declarations::Kind::Keyword, text[0, colon].strip}
          end
          if equals = TypeReader.find_top(text, "=")
            return {Declarations::Kind::Optional, text[0, equals].strip}
          end
          {Declarations::Kind::Required, text}
        end

        private def inline_end?(text : String) : Bool
          stripped = strip_comment(text).strip
          stripped.ends_with?("end") && (stripped.includes?("; end") || stripped.ends_with?(" end"))
        end

        private def line_opens_block?(text : String) : Bool
          return true if text.matches?(/\A(?:if|unless|case|begin|while|until|for)\b/)
          text.matches?(/\bdo\s*(\|[^|]*\|)?\z/)
        end

        private def strip_comment(line : String) : String
          line.split('#', 2).first
        end
      end
    end
  end
end
