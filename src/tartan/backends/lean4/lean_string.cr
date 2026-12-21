module Tartan
  module Backends
    module Lean4
      # Lean string literal escaping shared by the semantic and IR encoders.
      # Both encoders must quote names the same way, otherwise the agreement
      # check in the emitted module compares different strings.
      module LeanString
        extend self

        def escape(value : String) : String
          String.build do |io|
            io << '"'
            value.each_char { |char| write_escaped(io, char) }
            io << '"'
          end
        end

        # A Lean list literal of escaped strings, e.g. `["a", "b"]`.
        def list(values : Array(String)) : String
          "[" + values.map { |value| escape(value) }.join(", ") + "]"
        end

        private def write_escaped(io : IO, char : Char) : Nil
          case char
          when '\\'
            io << "\\\\"
          when '"'
            io << "\\\""
          when '\n'
            io << "\\n"
          when '\r'
            io << "\\r"
          when '\t'
            io << "\\t"
          else
            if char.ord < 0x20
              io << "\\u" << char.ord.to_s(16).rjust(4, '0')
            else
              io << char
            end
          end
        end
      end
    end
  end
end
