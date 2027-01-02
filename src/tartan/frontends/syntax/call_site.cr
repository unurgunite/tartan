module Tartan
  module Frontends
    module Syntax
      # One call expression with the types the translator inferred at the site.
      # The callers pass uses this to check each argument against an imported
      # declaration without walking the IR tree again.
      struct CallSite
        getter file : String
        getter line : Int32
        getter column : Int32
        getter caller : String
        getter owner : String?
        getter? class_method : Bool
        getter? self_receiver : Bool
        getter receiver_type : IR::Type?
        getter name : String
        getter args : Array(IR::Type)
        getter? block : Bool
        # The inferred block type at a call site when the frontend can derive
        # one; YARV call sites leave it nil.
        getter block_type : IR::Type?

        def initialize(
          @file : String,
          @line : Int32,
          @column : Int32,
          @caller : String,
          @owner : String?,
          @class_method : Bool,
          @self_receiver : Bool,
          @receiver_type : IR::Type?,
          @name : String,
          @args : Array(IR::Type),
          @block : Bool,
          @block_type : IR::Type? = nil,
        )
        end
      end
    end
  end
end
