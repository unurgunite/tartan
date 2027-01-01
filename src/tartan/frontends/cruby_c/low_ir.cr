require "../../ir"
require "../../contracts/declarations"
require "./clamp"
require "./bounds"

module Tartan
  module Frontends
    module CrubyC
      # One argument of a C call. The variable is the declared name when the
      # argument is a simple local or parameter reference.
      struct LowArgument
        getter name : String?
        getter expression : String

        def initialize(@name : String?, @expression : String)
        end
      end

      # A call in a C function body, with the source span the Clang AST gives it.
      struct LowCall
        getter name : String
        getter arguments : Array(LowArgument)
        getter span : IR::SourceSpan

        def initialize(@name : String, @arguments : Array(LowArgument), @span : IR::SourceSpan)
        end

        def variable : String?
          @arguments.first?.try(&.name)
        end
      end

      # One type fact on the path that reaches a check or an access: the
      # variable holds `type` when `positive` is true, and does not hold it
      # when `positive` is false.
      struct PathFact
        getter variable : String
        getter type : String
        getter? positive : Bool

        def initialize(@variable : String, @type : String, @positive : Bool)
        end

        def to_json(json : JSON::Builder) : Nil
          json.object do
            json.field "variable", @variable
            json.field "type", @type
            json.field "positive", @positive
          end
        end
      end

      # A `RB_TYPE_P` or `Check_Type` call that guards one argument.
      struct LowCheck
        getter name : String
        getter variable : String?
        getter span : IR::SourceSpan
        # The type facts that hold on the path reaching this check.
        getter facts : Array(PathFact)

        def initialize(
          @name : String,
          @variable : String?,
          @span : IR::SourceSpan,
          @facts : Array(PathFact) = [] of PathFact,
        )
        end
      end

      # A field or payload access such as `RARRAY_LEN` or `RSTRING_PTR`.
      struct LowFieldAccess
        getter operation : String
        getter variable : String?
        getter span : IR::SourceSpan
        # The type facts that hold on the path reaching this access.
        getter facts : Array(PathFact)

        def initialize(
          @operation : String,
          @variable : String?,
          @span : IR::SourceSpan,
          @facts : Array(PathFact) = [] of PathFact,
        )
        end
      end

      # A function body as the audit sees it.
      class LowFunction
        getter name : String
        getter params : Array(String)
        getter calls : Array(LowCall)
        getter checks : Array(LowCheck)
        getter accesses : Array(LowFieldAccess)
        getter findings : Array(Finding)
        getter clamps : Array(Clamp)
        getter unrecognised_clamps : Array(UnrecognisedClamp)
        getter bounds : Array(BoundsAccess)
        getter span : IR::SourceSpan?
        # The RBS-derived declaration matched to this C symbol, if any.
        property contract : Contracts::Declarations::Signature?

        def initialize(
          @name : String,
          @params : Array(String),
          @calls : Array(LowCall),
          @checks : Array(LowCheck),
          @accesses : Array(LowFieldAccess),
          @findings : Array(Finding),
          @span : IR::SourceSpan?,
          @clamps : Array(Clamp) = [] of Clamp,
          @unrecognised_clamps : Array(UnrecognisedClamp) = [] of UnrecognisedClamp,
          @contract : Contracts::Declarations::Signature? = nil,
          @bounds : Array(BoundsAccess) = [] of BoundsAccess,
        )
        end
      end

      # A C translation unit with the functions the audit could model.
      class LowFile
        getter path : String
        getter functions : Array(LowFunction)
        getter cutoffs : Array(IR::CutoffEvent)

        def initialize(@path : String, @functions : Array(LowFunction), @cutoffs : Array(IR::CutoffEvent))
        end
      end

      # A missing type check, with enough detail for a reviewer to act on it.
      struct Finding
        getter file : String
        getter function : String
        getter operation : String
        getter variable : String?
        getter span : IR::SourceSpan
        getter message : String

        def initialize(
          @file : String,
          @function : String,
          @operation : String,
          @variable : String?,
          @span : IR::SourceSpan,
          @message : String,
        )
        end

        def to_json(json : JSON::Builder) : Nil
          json.object do
            json.field "file", @file
            json.field "function", @function
            json.field "operation", @operation
            json.field "variable", @variable
            json.field "span" do
              write_span(json)
            end
            json.field "message", @message
          end
        end

        private def write_span(json : JSON::Builder) : Nil
          json.object do
            json.field "file", @span.file
            json.field "start_line", @span.start_line
            json.field "start_column", @span.start_column
            json.field "end_line", @span.end_line
            json.field "end_column", @span.end_column
          end
        end
      end

      # The complete audit of the requested paths.
      class Report
        getter files : Array(LowFile)
        getter findings : Array(Finding)

        def initialize(@files : Array(LowFile), @findings : Array(Finding))
        end

        def findings? : Bool
          !@findings.empty?
        end
      end
    end
  end
end
