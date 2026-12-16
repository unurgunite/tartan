module Tartan
  module IR
    # Why a frontend could not check an obligation.
    #
    # The set is closed on purpose: coverage numbers are only comparable across
    # releases when every cutoff carries exactly one of these reasons.  Adding a
    # reason needs a spec and a schema version bump.  Members are declared in
    # alphabetical token order so coverage JSON keys come out sorted.
    enum CutoffReason
      DeclaredShape
      DynamicDispatch
      ExternalDependency
      Metaprogramming
      MissingContract
      SearchLimitExceeded
      UnsupportedSyntax

      # The stable JSON token, for example `cutoff.missing_contract`.
      def to_token : String
        case self
        when DeclaredShape       then "cutoff.declared_shape"
        when DynamicDispatch     then "cutoff.dynamic_dispatch"
        when ExternalDependency  then "cutoff.external_dependency"
        when Metaprogramming     then "cutoff.metaprogramming"
        when MissingContract     then "cutoff.missing_contract"
        when SearchLimitExceeded then "cutoff.search_limit_exceeded"
        when UnsupportedSyntax   then "cutoff.unsupported_syntax"
        else                          raise ArgumentError.new("unknown cutoff reason: #{self}")
        end
      end

      # What a reader can do about the cutoff.  The CLI prints it under the
      # event and SARIF puts it in the rule and result properties.
      def hint : String
        case self
        when DeclaredShape       then "write a value the declared shape allows, or declare the wider shape"
        when DynamicDispatch     then "make the receiver's type explicit with an annotation or a declaration"
        when ExternalDependency  then "add a declaration for the external call with --declarations"
        when Metaprogramming     then "write the generated method out explicitly"
        when MissingContract     then "declare the callee with --declarations, or narrow the call to a type TARTAN knows"
        when SearchLimitExceeded then "simplify the method or narrow the recursive and union types"
        when UnsupportedSyntax   then "rewrite the construct in the supported subset, or report it as a frontend gap"
        else                          raise ArgumentError.new("unknown cutoff reason: #{self}")
        end
      end

      def self.from_token?(token : String) : CutoffReason?
        case token
        when "cutoff.declared_shape"        then DeclaredShape
        when "cutoff.dynamic_dispatch"      then DynamicDispatch
        when "cutoff.external_dependency"   then ExternalDependency
        when "cutoff.metaprogramming"       then Metaprogramming
        when "cutoff.missing_contract"      then MissingContract
        when "cutoff.search_limit_exceeded" then SearchLimitExceeded
        when "cutoff.unsupported_syntax"    then UnsupportedSyntax
        end
      end

      def self.from_token(token : String) : CutoffReason
        case token
        when "cutoff.declared_shape"        then DeclaredShape
        when "cutoff.dynamic_dispatch"      then DynamicDispatch
        when "cutoff.external_dependency"   then ExternalDependency
        when "cutoff.metaprogramming"       then Metaprogramming
        when "cutoff.missing_contract"      then MissingContract
        when "cutoff.search_limit_exceeded" then SearchLimitExceeded
        when "cutoff.unsupported_syntax"    then UnsupportedSyntax
        else                                     raise ArgumentError.new("unknown cutoff token: #{token}")
        end
      end
    end
  end
end
