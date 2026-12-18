require "./hir"

module Tartan
  module Frontends
    module ZJIT
      # Reads the text printed by `ruby --zjit --zjit-dump-hir`.
      module Parser
        extend self

        # Parse a dump file on disk.
        def parse_file(path : String) : Array(Function)
          parse(File.read(path), path)
        rescue ex : File::Error
          raise ParseError.new("cannot read #{path}: #{ex.message}")
        end

        # Parse one or more `Optimized HIR:` functions from a dump.
        def parse(source : String, path : String = "<hir>") : Array(Function)
          functions = [] of Function
          function = nil
          block = nil
          source.each_line.with_index(1) do |raw, lineno|
            stripped = raw.chomp.strip
            next if stripped.empty?
            function, block = parse_line(stripped, path, lineno, functions, function, block)
          end
          raise ParseError.new("no HIR functions in #{path}") if functions.empty?
          functions
        end

        private def parse_line(
          text : String,
          path : String,
          lineno : Int32,
          functions : Array(Function),
          function : Function?,
          block : Block?,
        ) : Tuple(Function?, Block?)
          return {nil, nil} if heading_line?(text)
          return parse_function_line(text, path, lineno, functions) if text.starts_with?("fn ")
          return {function, block} unless function
          return parse_block_line(text, path, lineno, function) if block_header?(text)
          raise ParseError.new("#{path}:#{lineno}: instruction outside a block") unless block
          block.instructions << parse_instruction(text, path, lineno)
          {function, block}
        end

        private def heading_line?(text : String) : Bool
          text == "Optimized HIR:" || text == "Unoptimized HIR:" || text == "HIR:"
        end

        private def block_header?(text : String) : Bool
          text.starts_with?("bb") && text.ends_with?(":")
        end

        private def parse_function_line(
          text : String,
          path : String,
          lineno : Int32,
          functions : Array(Function),
        ) : Tuple(Function?, Block?)
          parsed = parse_function_header(text, path, lineno)
          functions << parsed
          {parsed, nil}
        end

        private def parse_block_line(
          text : String,
          path : String,
          lineno : Int32,
          function : Function,
        ) : Tuple(Function?, Block?)
          parsed = parse_block_header(text, path, lineno)
          function.blocks << parsed
          {function, parsed}
        end

        private def parse_function_header(text : String, path : String, lineno : Int32) : Function
          body = text[3..]
          body = body[0, body.size - 1]
          at = body.rindex('@')
          raise ParseError.new("#{path}:#{lineno}: malformed function header #{text.inspect}") unless at
          name = body[0, at]
          rest = body[(at + 1)..]
          colon = rest.rindex(':')
          raise ParseError.new("#{path}:#{lineno}: malformed function header #{text.inspect}") unless colon
          file = rest[0, colon]
          line = rest[(colon + 1)..].to_i?
          raise ParseError.new("#{path}:#{lineno}: malformed function line in #{text.inspect}") unless line
          Function.new(name, file, line)
        end

        private def parse_block_header(text : String, path : String, lineno : Int32) : Block
          match = /\Abb(\d+)(?:\((.*)\))?:\z/.match(text)
          raise ParseError.new("#{path}:#{lineno}: malformed block header #{text.inspect}") unless match
          params = [] of ValueRef
          arguments = match[2]?
          if arguments && !arguments.empty?
            split_operands(arguments).each do |argument|
              ref = parse_value_ref(argument)
              unless ref
                raise ParseError.new("#{path}:#{lineno}: malformed block parameter #{argument.inspect}")
              end
              params << ref
            end
          end
          Block.new("bb#{match[1]}", params)
        end

        private def parse_value_ref(text : String) : ValueRef?
          name, separator, type = text.partition(':')
          return if separator.empty? || type.empty?
          ValueRef.new(name.strip, type.strip)
        end

        private def parse_instruction(text : String, path : String, lineno : Int32) : Instruction
          clean = text.sub(/\s+#.*\z/, "")
          match = /\Av(\d+):(.+?)\s*=\s*(.+)\z/.match(clean)
          if match
            id = "v#{match[1]}"
            declared_type = match[2].strip
            rhs = match[3].strip
          else
            id = nil
            declared_type = nil
            rhs = clean
          end
          parts = rhs.split(/\s+/, 2)
          opcode = parts[0]
          rest = parts[1]?
          operands = rest ? split_operands(rest) : [] of String
          Instruction.new(id, declared_type, opcode, operands, lineno, text)
        rescue ex : ParseError
          raise ex
        rescue
          raise ParseError.new("#{path}:#{lineno}: malformed instruction #{text.inspect}")
        end

        private def split_operands(text : String) : Array(String)
          operands = [] of String
          depth = 0
          quote = nil
          start = 0
          index = 0
          while index < text.size
            char = text[index]
            quote = next_quote(quote, text, index, char)
            depth = next_depth(depth, char, quote)
            if char == ',' && depth == 0 && quote.nil?
              operand = text[start...index].strip
              operands << operand unless operand.empty?
              start = index + 1
            end
            index += 1
          end
          operand = text[start..].strip
          operands << operand unless operand.empty?
          operands
        end

        private def next_quote(quote : Char?, text : String, index : Int32, char : Char) : Char?
          return if quote && closing_quote?(text, index, quote, char)
          return char if quote.nil? && quote_char?(char)
          quote
        end

        private def next_depth(depth : Int32, char : Char, quote : Char?) : Int32
          return depth if quote
          return depth + 1 if open_delimiter?(char)
          return depth - 1 if close_delimiter?(char) && depth > 0
          depth
        end

        private def quote_char?(char : Char) : Bool
          char == '"' || char == '\''
        end

        private def closing_quote?(text : String, index : Int32, quote : Char, char : Char) : Bool
          char == quote && (index == 0 || text[index - 1] != '\\')
        end

        private def open_delimiter?(char : Char) : Bool
          char == '(' || char == '[' || char == '{'
        end

        private def close_delimiter?(char : Char) : Bool
          char == ')' || char == ']' || char == '}'
        end
      end
    end
  end
end
