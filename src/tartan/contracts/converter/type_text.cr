module Tartan
  module Contracts
    module Converter
      # Renders an IR type back into the declaration type language.  The
      # converter parses RBS and Sorbet types into IR so methods can be merged
      # with the rest of TARTAN, then writes them in the one syntax the
      # declarations loader accepts.
      module TypeText
        extend self

        def render(type : IR::Type, depth : Int32 = 0) : String
          check_depth(depth)
          case type
          when IR::Type::Nominal      then render_nominal(type, depth)
          when IR::Type::Union        then render_members(type.members, " | ", depth)
          when IR::Type::Intersection then render_members(type.members, " & ", depth)
          when IR::Type::Tuple        then render_tuple(type, depth)
          when IR::Type::Proc         then render_proc(type, depth)
          else                             primitive(type)
          end
        end

        private def primitive(type : IR::Type) : String
          case type
          when IR::Type::Bot      then "bot"
          when IR::Type::Top      then "untyped"
          when IR::Type::NilTy    then "nil"
          when IR::Type::BoolTy   then "bool"
          when IR::Type::IntTy    then "Integer"
          when IR::Type::FloatTy  then "Float"
          when IR::Type::StringTy then "String"
          when IR::Type::SymbolTy then "Symbol"
          when IR::Type::SelfTy   then "self"
          else                         raise Unsupported.new("cannot render type #{type.class} in a declaration")
          end
        end

        private def render_members(members : Array(IR::Type), separator : String, depth : Int32) : String
          members.map { |member| render(member, depth) }.join(separator)
        end

        private def render_nominal(type : IR::Type::Nominal, depth : Int32) : String
          return type.name if type.args.empty?
          args = type.args.map { |arg| render(arg, depth + 1) }.join(", ")
          "#{type.name}(#{args})"
        end

        private def render_tuple(type : IR::Type::Tuple, depth : Int32) : String
          elems = type.elems.map { |elem| render(elem, depth + 1) }.join(", ")
          "Tuple(#{elems})"
        end

        # `Proc(Param1, Param2, Ret)` keeps the parameter list and the return
        # type; the declaration parser turns the last argument back into the
        # return type.
        private def render_proc(type : IR::Type::Proc, depth : Int32) : String
          parts = type.params.map { |param| render(param, depth + 1) }
          parts << render(type.ret, depth + 1)
          "Proc(#{parts.join(", ")})"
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
