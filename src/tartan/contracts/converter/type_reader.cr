module Tartan
  module Contracts
    module Converter
      # Parses the RBS and Sorbet type syntax into the IR type algebra.  Only
      # the types the declarations document can express are mapped; anything
      # else raises Unsupported so the caller can report it instead of
      # widening it to Top.
      module TypeReader
        extend self

        RBS_PRIMITIVES = {
          "Integer"  => IR::Type::IntTy.new,
          "int"      => IR::Type::IntTy.new,
          "Float"    => IR::Type::FloatTy.new,
          "String"   => IR::Type::StringTy.new,
          "string"   => IR::Type::StringTy.new,
          "Symbol"   => IR::Type::SymbolTy.new,
          "bool"     => IR::Type::BoolTy.new,
          "nil"      => IR::Type::NilTy.new,
          "Nil"      => IR::Type::NilTy.new,
          "top"      => IR::Type::Top.new,
          "bot"      => IR::Type::Bot.new,
          "void"     => IR::Type::Top.new,
          "untyped"  => IR::Type::Top.new,
          "self"     => IR::Type::SelfTy.new,
          "instance" => IR::Type::SelfTy.new,
        }

        SORBET_ATOMS = {
          "T.untyped"   => IR::Type::Top.new,
          "untyped"     => IR::Type::Top.new,
          "void"        => IR::Type::Top.new,
          "T.noreturn"  => IR::Type::Bot.new,
          "T.self_type" => IR::Type::SelfTy.new,
          "self"        => IR::Type::SelfTy.new,
          "T::Boolean"  => IR::Type::BoolTy.new,
          "bool"        => IR::Type::BoolTy.new,
          "Boolean"     => IR::Type::BoolTy.new,
          "TrueClass"   => IR::Type::BoolTy.new,
          "FalseClass"  => IR::Type::BoolTy.new,
          "NilClass"    => IR::Type::NilTy.new,
          "nil"         => IR::Type::NilTy.new,
        }

        def read_rbs(text : String, depth : Int32 = 0) : IR::Type
          parse_rbs(text.strip, depth)
        end

        def read_sorbet(text : String, depth : Int32 = 0) : IR::Type
          parse_sorbet(text.strip, depth)
        end

        # Splits on a separator only at the outer nesting level, so generic
        # arguments, tuples and nested calls stay together.
        def split_top(text : String, separator : Char) : Array(String)
          parts = [] of String
          depth = 0
          quote : Char? = nil
          current = String::Builder.new
          text.each_char do |char|
            if char == separator && depth.zero? && quote.nil?
              parts << current.to_s.strip
              current = String::Builder.new
            else
              current << char
              depth, quote = advance_state(char, depth, quote)
            end
          end
          parts << current.to_s.strip
          parts
        end

        def find_top(text : String, needle : String) : Int32?
          depth = 0
          quote : Char? = nil
          text.each_char_with_index do |char, index|
            if depth.zero? && quote.nil? && text[index, needle.size] == needle
              return index
            end
            depth, quote = advance_state(char, depth, quote)
          end
          nil
        end

        def find_top_colon(text : String) : Int32?
          depth = 0
          quote : Char? = nil
          text.each_char_with_index do |char, index|
            if char == ':' && depth.zero? && quote.nil? && colon_boundary?(text, index)
              return index
            end
            depth, quote = advance_state(char, depth, quote)
          end
          nil
        end

        private def colon_boundary?(text : String, index : Int32) : Bool
          previous = index.positive? ? text[index - 1] : ' '
          following = index + 1 < text.size ? text[index + 1] : ' '
          previous != ':' && following != ':'
        end

        private def advance_state(char : Char, depth : Int32, quote : Char?) : Tuple(Int32, Char?)
          if quote
            {depth, char == quote ? nil : quote}
          elsif char == '"' || char == '\''
            {depth, char}
          else
            {depth + depth_delta(char), nil}
          end
        end

        private def depth_delta(char : Char) : Int32
          case char
          when '(', '[', '{' then 1
          when ')', ']', '}' then -1
          else                    0
          end
        end

        def wrapped?(text : String, open : Char, close : Char) : Bool
          return false unless text.starts_with?(open) && text.ends_with?(close)
          depth = 0
          text.each_char_with_index do |char, index|
            if char == open
              depth += 1
            elsif char == close
              depth -= 1
              return false if depth.zero? && index < text.size - 1
            end
          end
          depth.zero?
        end

        private def parse_rbs(text : String, depth : Int32) : IR::Type
          check_depth(depth)
          text = unwrap_parens(text)
          raise Unsupported.new("empty RBS type") if text.empty?
          union = parse_rbs_union(text, depth)
          return union if union
          return nilable_rbs(text, depth) if text.ends_with?('?')
          return tuple_rbs(text, depth) if text.starts_with?('[') && text.ends_with?(']')
          return proc_rbs(text, depth) if text.starts_with?('^') || text.starts_with?('{')
          reject_rbs_shape(text)
          return generic_rbs(text, depth) if generic_rbs?(text)
          absolute = text.starts_with?("::")
          bare = absolute ? text[2..] : text
          return RBS_PRIMITIVES[bare] if RBS_PRIMITIVES.has_key?(bare)
          return IR::Type::Nominal.new(text) if plain_name?(bare)
          raise Unsupported.new("unsupported RBS type #{text.inspect}")
        end

        # A procedure `^(A) -> B` or block `{ (A) -> B }` type becomes the
        # structural `IR::Type::Proc` with its parameter and return types, so
        # the declaration records the shape rather than a bare `Proc` name.
        private def proc_rbs(text : String, depth : Int32) : IR::Type
          body = if text.starts_with?('^')
                   text[1..].strip
                 elsif text.starts_with?('{') && text.ends_with?('}')
                   text[1..-2].strip
                 else
                   raise Unsupported.new("unsupported RBS type #{text.inspect}")
                 end
          arrow = find_top(body, "->")
          raise Unsupported.new("procedure type has no return arrow") unless arrow
          params_text = body[0, arrow].strip
          return_text = body[(arrow + 2)..].strip
          raise Unsupported.new("procedure type has no return type") if return_text.empty?
          params = proc_params(params_text, depth)
          ret = parse_rbs(return_text, depth + 1)
          IR::Type::Proc.new(params, ret)
        end

        private def proc_params(text : String, depth : Int32) : Array(IR::Type)
          unless text.starts_with?('(')
            raise Unsupported.new("procedure parameters are not parenthesized")
          end
          inner, rest = parentheses_parts(text)
          params = [] of IR::Type
          unless inner.strip.empty?
            split_top(inner, ',').each do |token|
              next if token.strip.empty?
              params << proc_param(token, depth + 1)
            end
          end
          rest = rest.strip
          if !rest.empty? && (rest.starts_with?('{') || rest.starts_with?("?{"))
            block = rest.starts_with?('?') ? rest[1..] : rest
            proc_block_param(params, block, depth + 1)
          elsif !rest.empty?
            raise Unsupported.new("unsupported procedure type #{text.inspect}")
          end
          params
        end

        # A procedure type can carry its own block clause; the block becomes
        # one more parameter so the type records the block shape.
        private def proc_block_param(params : Array(IR::Type), block : String, depth : Int32) : Nil
          block_type = proc_rbs(block, depth)
          params << block_type
        end

        private def parentheses_parts(text : String) : Tuple(String, String)
          depth = 0
          text.each_char_with_index do |char, index|
            depth += depth_delta(char)
            if depth.zero?
              inner = text[1, index - 1]
              rest = index + 1 < text.size ? text[(index + 1)..] : ""
              return {inner, rest}
            end
          end
          raise Unsupported.new("unbalanced parentheses in procedure type")
        end

        private def proc_param(token : String, depth : Int32) : IR::Type
          text = token.strip
          raise Unsupported.new("empty procedure parameter") if text.empty?
          optional = text.starts_with?('?')
          if text.starts_with?("**")
            text = text[2..].strip
          elsif text.starts_with?('*') || optional
            text = text[1..].strip
          end
          raise Unsupported.new("missing type for procedure parameter") if text.empty?
          if match = /\A(.+?)\s+([a-z_][A-Za-z0-9_]*)\z/.match(text)
            prefix = match[1].strip
            text = prefix unless prefix.ends_with?("|") || prefix.ends_with?("&")
          end
          type = parse_rbs(text, depth)
          return type unless optional
          IR::Type::Union.new([type, IR::Type::NilTy.new]).normalize
        end

        private def parse_rbs_union(text : String, depth : Int32) : IR::Type?
          if split_top(text, '&').size > 1
            raise Unsupported.new("intersection types are not supported")
          end
          members = split_top(text, '|')
          return if members.size == 1
          IR::Type::Union.new(members.map { |member| parse_rbs(member, depth) }).normalize
        end

        private def nilable_rbs(text : String, depth : Int32) : IR::Type
          inner = parse_rbs(text[0, text.size - 1], depth)
          return inner if inner.is_a?(IR::Type::Top)
          IR::Type::Union.new([inner, IR::Type::NilTy.new]).normalize
        end

        private def tuple_rbs(text : String, depth : Int32) : IR::Type
          tuple_type(text, depth, :rbs)
        end

        private def reject_rbs_shape(text : String) : Nil
          if text.starts_with?('{') || text.starts_with?('^')
            raise Unsupported.new("block and procedure types are not supported")
          end
        end

        private def generic_rbs?(text : String) : Bool
          open = text.index('[')
          return false unless open && text.ends_with?(']') && open > 0
          name = text[0, open].strip
          name = name[2..] if name.starts_with?("::")
          plain_name?(name)
        end

        private def generic_rbs(text : String, depth : Int32) : IR::Type
          open = text.index!('[')
          name = text[0, open].strip
          inner = text[(open + 1)..-2]
          args = split_top(inner, ',').map { |arg| parse_rbs(arg, depth + 1) }
          IR::Type::Nominal.new(name, args)
        end

        private def parse_sorbet(text : String, depth : Int32) : IR::Type
          check_depth(depth)
          text = unwrap_parens(text)
          raise Unsupported.new("empty Sorbet type") if text.empty?
          reject_sorbet_all(text)
          union = parse_sorbet_union(text, depth)
          return union if union
          return nilable_sorbet(text, depth) if text.ends_with?('?')
          parse_sorbet_call(text, depth)
        end

        private def parse_sorbet_union(text : String, depth : Int32) : IR::Type?
          members = split_top(text, '|')
          return if members.size == 1
          IR::Type::Union.new(members.map { |member| parse_sorbet(member, depth) }).normalize
        end

        private def nilable_sorbet(text : String, depth : Int32) : IR::Type
          inner = parse_sorbet(text[0, text.size - 1], depth)
          return inner if inner.is_a?(IR::Type::Top)
          IR::Type::Union.new([inner, IR::Type::NilTy.new]).normalize
        end

        private def parse_sorbet_call(text : String, depth : Int32) : IR::Type
          return sorbet_nilable(text, depth) if call?(text, "T.nilable")
          return sorbet_any(text, depth) if call?(text, "T.any")
          return tuple_type(text, depth, :sorbet) if text.starts_with?('[') && text.ends_with?(']')
          return sorbet_generic(text, depth, "T::Array[", "Array") if text.starts_with?("T::Array[")
          return sorbet_generic(text, depth, "T::Hash[", "Hash") if text.starts_with?("T::Hash[")
          return sorbet_generic(text, depth, "T::Set[", "Set") if text.starts_with?("T::Set[")
          return sorbet_generic(text, depth, "T.class_of(", "Class") if text.starts_with?("T.class_of(")
          if generic_bracket?(text)
            return sorbet_bracket_generic(text, depth)
          end
          reject_sorbet_shape(text)
          atom_sorbet(text)
        end

        private def call?(text : String, name : String) : Bool
          text.starts_with?("#{name}(") && text.ends_with?(')')
        end

        private def sorbet_nilable(text : String, depth : Int32) : IR::Type
          inner = parse_sorbet(text["T.nilable(".size..-2], depth + 1)
          return inner if inner.is_a?(IR::Type::Top)
          IR::Type::Union.new([inner, IR::Type::NilTy.new]).normalize
        end

        private def sorbet_any(text : String, depth : Int32) : IR::Type
          inner = text["T.any(".size..-2]
          members = split_top(inner, ',').map { |member| parse_sorbet(member, depth + 1) }
          IR::Type::Union.new(members).normalize
        end

        private def sorbet_generic(text : String, depth : Int32, prefix : String, name : String) : IR::Type
          open = prefix.size - 1
          inner = text[(open + 1)..-2]
          args = split_top(inner, ',').map { |arg| parse_sorbet(arg, depth + 1) }
          IR::Type::Nominal.new(name, args)
        end

        private def generic_bracket?(text : String) : Bool
          open = text.index('[')
          !open.nil? && text.ends_with?(']') && open > 0 && plain_name?(text[0, open].strip)
        end

        private def sorbet_bracket_generic(text : String, depth : Int32) : IR::Type
          open = text.index!('[')
          name = text[0, open].strip.sub(/\AT::/, "")
          inner = text[(open + 1)..-2]
          args = split_top(inner, ',').map { |arg| parse_sorbet(arg, depth + 1) }
          IR::Type::Nominal.new(name, args)
        end

        private def reject_sorbet_all(text : String) : Nil
          if call?(text, "T.all")
            raise Unsupported.new("intersection types (T.all) are not supported")
          end
        end

        private def reject_sorbet_shape(text : String) : Nil
          if text.starts_with?('{') || text.includes?("->") || text.starts_with?("T.proc")
            raise Unsupported.new("block and procedure types are not supported")
          end
        end

        private def atom_sorbet(text : String) : IR::Type
          atom = SORBET_ATOMS[text]? || RBS_PRIMITIVES[text]?
          return atom if atom
          return IR::Type::Nominal.new(text) if plain_name?(text)
          raise Unsupported.new("unsupported Sorbet type #{text.inspect}")
        end

        private def tuple_type(text : String, depth : Int32, flavor : Symbol) : IR::Type
          inner = text[1..-2].strip
          return IR::Type::Tuple.new([] of IR::Type) if inner.empty?
          elems = split_top(inner, ',').map do |elem|
            flavor == :rbs ? parse_rbs(elem, depth + 1) : parse_sorbet(elem, depth + 1)
          end
          IR::Type::Tuple.new(elems)
        end

        private def unwrap_parens(text : String) : String
          text = text.strip
          return unwrap_parens(text[1..-2]) if wrapped?(text, '(', ')')
          text
        end

        private def plain_name?(text : String) : Bool
          !text.empty? && text.matches?(/\A[A-Za-z_][A-Za-z0-9_:]*\z/)
        end

        private def check_depth(depth : Int32) : Nil
          limit = Limits.max_type_depth
          return unless limit
          if depth.to_i64 > limit
            raise Unsupported.new("type nesting exceeds #{limit} levels (#{Limits::MAX_TYPE_DEPTH_ENV})")
          end
        end
      end
    end
  end
end
