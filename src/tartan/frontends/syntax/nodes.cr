require "../../ir"

module Tartan
  module Frontends
    module Syntax
      # A node of the neutral syntax tree.
      #
      # The tree exists so that only the adapter names the Crystal compiler
      # API.  Everything downstream walks these nodes, which keeps a compiler
      # upgrade a one-file change.
      abstract class Node
        getter span : IR::SourceSpan?

        def initialize(@span : IR::SourceSpan? = nil)
        end
      end

      # A `module` body.
      class ModuleNode < Node
        getter name : String
        getter body : Node?

        def initialize(@name : String, @body : Node?, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # A `class` or `struct` body.
      class ClassNode < Node
        getter name : String
        getter body : Node?
        getter superclass : String?

        def initialize(@name : String, @body : Node?, span : IR::SourceSpan? = nil, @superclass : String? = nil)
          super(span)
        end
      end

      # A `def` with its declared signature.
      class DefNode < Node
        getter name : String
        getter params : Array(ParamNode)
        getter return_type : IR::Type?
        getter body : Node?
        # Set when the signature itself is outside the supported subset.  The
        # method still exists, so it stays in the tree and becomes one cutoff
        # instead of discarding the file.
        getter problem : UnsupportedNode?
        # True for `def self.foo`.
        getter? class_method : Bool

        def initialize(
          @name : String,
          @params : Array(ParamNode),
          @return_type : IR::Type?,
          @body : Node?,
          span : IR::SourceSpan? = nil,
          @problem : UnsupportedNode? = nil,
          @class_method : Bool = false,
        )
          super(span)
        end
      end

      # A `def` parameter.
      class ParamNode < Node
        getter name : String
        getter type : IR::Type?
        # The default value, which may bind further locals before the body runs.
        getter default : Node?
        # How a caller passes it: `:required` and `:optional` bind by position,
        # `:keyword` binds by name, so a declared signature has to agree.
        getter kind : Symbol

        def initialize(
          @name : String,
          @type : IR::Type?,
          span : IR::SourceSpan? = nil,
          @default : Node? = nil,
          @kind : Symbol = :required,
        )
          super(span)
        end

        def keyword? : Bool
          @kind == :keyword
        end
      end

      # A read of `@name`.  The type comes from a write earlier in the same
      # method, so a read with nothing written before it is `Top`.
      class IvarReadNode < Node
        getter name : String

        def initialize(@name : String, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # A read of `$name`.  A global is shared by the whole process, so the type
      # comes from a write earlier in the same method and is `Top` otherwise.
      class GlobalReadNode < Node
        getter name : String

        def initialize(@name : String, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # A write to `$name`.
      class GlobalWriteNode < Node
        getter name : String
        getter value : Node

        def initialize(@name : String, @value : Node, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # A write to `@name`.
      class IvarWriteNode < Node
        getter name : String
        getter value : Node

        def initialize(@name : String, @value : Node, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # A read and a write of the same slot: `@x ||= v`, `x += v`, `$x &&= v`.
      #
      # The slot keeps one of two values, the one it held or the one assigned, so
      # the type after the statement is their union unless the old type decides
      # which branch runs.  An operator form carries the operator and yields what
      # that call yields.
      class OpAssignNode < Node
        enum Target
          Local
          Ivar
          Global
        end

        # `||=` and `&&=` short-circuit differently, so the type afterwards is
        # not the same union in both cases.
        enum Kind
          Or
          And
          Operator
        end

        getter name : String
        getter target : Target
        getter value : Node
        getter operator : String?
        getter kind : Kind

        def initialize(
          @name : String,
          @target : Target,
          @value : Node,
          @operator : String? = nil,
          @kind : Kind = Kind::Operator,
          span : IR::SourceSpan? = nil,
        )
          super(span)
        end
      end

      # `a, b = 1, 2` binds several names to parts of one value.
      #
      # The parts are not tracked positionally: every target gets the element
      # type of the value, so `a, b = 1, "two"` gives both `Int | String`.  That
      # is sound and, unlike a positional guess, needs no tuple type.
      class MultiAssignNode < Node
        getter names : Array(String)
        getter value : Node

        def initialize(@names : Array(String), @value : Node, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # `while cond ... end` / `until cond ... end`.
      class LoopNode < Node
        getter condition : Node
        getter body : Node

        def initialize(@condition : Node, @body : Node, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # `alias new old` gives one method body a second name.
      #
      # The alias carries no code of its own, so it is not a second method: a
      # call to the new name is a call to the target, and the target is what gets
      # proved.  A delegating `def` would need splat and arity modelling to be
      # faithful, and it would prove the same body twice.  A later `def` of the
      # same name takes the name back, because Ruby copies the body at the alias.
      #
      # `alias $new $old` is the same idea over globals, which is why the node
      # carries a flag instead of being a second type.
      class AliasNode < Node
        getter name : String
        getter target : String
        getter? class_method : Bool
        getter? global : Bool

        def initialize(
          @name : String,
          @target : String,
          span : IR::SourceSpan? = nil,
          @class_method : Bool = false,
          @global : Bool = false,
        )
          super(span)
        end
      end

      # A read of a constant.
      class ConstantReadNode < Node
        getter name : String

        def initialize(@name : String, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # An assignment to a constant.  The frontend types it before translating
      # the methods, so a write inside a method is not supported.
      class ConstantWriteNode < Node
        getter name : String
        getter value : Node

        def initialize(@name : String, @value : Node, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # A value built from parts, such as an array, a hash or an interpolated
      # string.
      #
      # The IR tracks types rather than values, so a constructor appears as the
      # parts it evaluates and the type it produces.  That is enough to type the
      # method without claiming anything about the parts' contents.
      class ConstructNode < Node
        getter name : String
        getter args : Array(Node)
        getter type : IR::Type
        # Which arguments determine the element type: every part of a list, only
        # the values of a hash.  Empty when the type has no parameter.
        getter element_indexes : Array(Int32)
        # Which arguments determine the key type of a hash.  Empty for anything
        # that has no keys to describe.
        getter key_indexes : Array(Int32)

        def initialize(
          @name : String,
          @args : Array(Node),
          @type : IR::Type,
          span : IR::SourceSpan? = nil,
          @element_indexes : Array(Int32) = [] of Int32,
          @key_indexes : Array(Int32) = [] of Int32,
        )
          super(span)
        end
      end

      # A `case`/`when`, with an optional subject and an optional `else`.
      class CaseNode < Node
        getter subject : Node?
        getter whens : Array(WhenNode)
        getter else_node : Node?

        def initialize(
          @subject : Node?,
          @whens : Array(WhenNode),
          @else_node : Node?,
          span : IR::SourceSpan? = nil,
        )
          super(span)
        end
      end

      # One `when` arm of a `case`.
      class WhenNode < Node
        getter conditions : Array(Node)
        getter body : Node

        def initialize(@conditions : Array(Node), @body : Node, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # `begin`/`rescue`/`ensure`.  The body may raise, so the value is either
      # the body's type or the rescue's.
      class RescueNode < Node
        getter body : Node
        getter rescue_body : Node
        # The variable `rescue => e` binds for the rescue body.
        getter variable : String?
        # Exception class names named by this rescue clause; empty for a bare
        # `rescue`.
        getter caught : Array(String)
        # A synthetic node in a rescue chain whose body is the previous handler,
        # not a protected body of its own.
        getter? chained : Bool

        def initialize(
          @body : Node,
          @rescue_body : Node,
          @variable : String? = nil,
          span : IR::SourceSpan? = nil,
          @caught : Array(String) = [] of String,
          @chained : Bool = false,
        )
          super(span)
        end
      end

      # Expressions evaluated in order.
      # A constant named by its path, such as `Deep::Inner` in `include Deep::Inner`.
      class ConstantPathNode < Node
        getter path : String

        def initialize(@path : String, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      class SeqNode < Node
        getter nodes : Array(Node)

        def initialize(@nodes : Array(Node), span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # A conditional, with an optional `else`.
      class IfNode < Node
        getter cond : Node
        getter then_node : Node
        getter else_node : Node?

        def initialize(@cond : Node, @then_node : Node, @else_node : Node?, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # An `is_a?` or `nil?` test.
      class IsANode < Node
        getter subject : Node
        getter type : IR::Type
        getter? nil_check : Bool

        def initialize(@subject : Node, @type : IR::Type, @nil_check : Bool, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # A local assignment.
      class AssignNode < Node
        getter name : String
        getter value : Node

        def initialize(@name : String, @value : Node, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # A typed local declaration: `x : T` or `x : T = value`.
      #
      # The declared type is the variable's static type even though the value
      # may be narrower, so a later read is typed by the declaration.
      class TypeDeclNode < Node
        getter name : String
        getter declared_type : IR::Type
        getter value : Node?

        def initialize(
          @name : String,
          @declared_type : IR::Type,
          @value : Node? = nil,
          span : IR::SourceSpan? = nil,
        )
          super(span)
        end
      end

      # A call, with an optional receiver.
      class CallNode < Node
        getter receiver : Node?
        getter name : String
        getter args : Array(Node)
        getter block : BlockNode?

        def initialize(
          @receiver : Node?,
          @name : String,
          @args : Array(Node),
          @block : BlockNode? = nil,
          span : IR::SourceSpan? = nil,
        )
          super(span)
        end
      end

      # A block attached to a call.  The parameters are names only: what they
      # bind depends on the callee and on the receiver, so the translator
      # decides their types rather than the parser.
      class BlockNode < Node
        getter params : Array(String)
        getter body : Node

        def initialize(@params : Array(String), @body : Node, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # A local variable read.
      class VarNode < Node
        getter name : String

        def initialize(@name : String, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # `self`, the receiver the method was called on.
      #
      # The node carries nothing: the type of `self` is the enclosing class,
      # which the translator already knows.  A call whose receiver is this node
      # is a call into the same class, so it resolves like a bare call.
      class SelfNode < Node
      end

      # A literal value.
      class LitNode < Node
        getter value : IR::LiteralValue

        def initialize(@value : IR::LiteralValue, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # An explicit `return`.
      class ReturnNode < Node
        getter value : Node

        def initialize(@value : Node, span : IR::SourceSpan? = nil)
          super(span)
        end
      end

      # An empty expression, such as the missing `else` of a conditional.
      class NopNode < Node
      end

      # A construct the adapter could not translate.
      #
      # It stays in the tree so one unsupported construct cannot discard the
      # methods around it; the translator turns it into a per-method cutoff.
      class UnsupportedNode < Node
        getter reason : IR::CutoffReason
        getter detail : String

        def initialize(@reason : IR::CutoffReason, @detail : String, span : IR::SourceSpan? = nil)
          super(span)
        end
      end
    end
  end
end
