module Tartan
  module IR
    # Why a frontend could not check an obligation.
    #
    # The set is closed on purpose: coverage numbers are only comparable across
    # releases when every cutoff carries exactly one of these reasons.  Adding a
    # reason needs a spec and a schema version bump.  Members are declared in
    # alphabetical token order so coverage JSON keys come out sorted.
    enum CutoffReason
      DynamicDispatch
      ExternalDependency
      Metaprogramming
      MissingContract
      SearchLimitExceeded
      UnsupportedSyntax

      # The stable JSON token, for example `cutoff.missing_contract`.
      def to_token : String
        case self
        when DynamicDispatch     then "cutoff.dynamic_dispatch"
        when ExternalDependency  then "cutoff.external_dependency"
        when Metaprogramming     then "cutoff.metaprogramming"
        when MissingContract     then "cutoff.missing_contract"
        when SearchLimitExceeded then "cutoff.search_limit_exceeded"
        when UnsupportedSyntax   then "cutoff.unsupported_syntax"
        else                          raise ArgumentError.new("unknown cutoff reason: #{self}")
        end
      end

      def self.from_token(token : String) : CutoffReason
        case token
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
