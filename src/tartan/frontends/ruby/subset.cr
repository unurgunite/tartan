require "./node_table"

module Tartan
  module Frontends
    module Ruby
      # Every prism node type is either translated by the adapter or listed
      # here with the reason it is not.  A spec asserts the two sets cover
      # `NodeTable::DEFINITIONS`, so a new prism release cannot add a node
      # silently, and a node the adapter stops handling cannot keep a stale
      # reason.
      #
      # The reason is what a cutoff says, so it names the construct rather than
      # the node: `multiple assignment is not modelled` is a fact about the
      # source, while `MultiWriteNode` is a fact about prism.
      module Subset
        extend self

        UNSUPPORTED = {
          "AliasGlobalVariableNode"           => "global aliases are not modelled",
          "AliasMethodNode"                   => "method aliases are not modelled",
          "AlternationPatternNode"            => "pattern matching is not modelled",
          "ArgumentsNode"                     => "an argument list is read through its call",
          "ArrayPatternNode"                  => "pattern matching is not modelled",
          "AssocSplatNode"                    => "a hash splat is not modelled",
          "BackReferenceReadNode"             => "regexp back-references are not modelled",
          "BlockArgumentNode"                 => "a `&blk` argument is not modelled",
          "BlockLocalVariableNode"            => "block-local variables are not modelled",
          "BlockNode"                         => "a block is read through its call",
          "BreakNode"                         => "`break` is not modelled",
          "CallAndWriteNode"                  => "`x.foo &&= v` is not modelled",
          "CallOperatorWriteNode"             => "`x.foo += v` is not modelled",
          "CallOrWriteNode"                   => "`x.foo ||= v` is not modelled",
          "CallTargetNode"                    => "an assignment target is not modelled",
          "CapturePatternNode"                => "pattern matching is not modelled",
          "CaseMatchNode"                     => "pattern matching is not modelled",
          "ClassVariableAndWriteNode"         => "class variables are not modelled",
          "ClassVariableOperatorWriteNode"    => "class variables are not modelled",
          "ClassVariableOrWriteNode"          => "class variables are not modelled",
          "ClassVariableReadNode"             => "class variables are not modelled",
          "ClassVariableTargetNode"           => "class variables are not modelled",
          "ClassVariableWriteNode"            => "class variables are not modelled",
          "ConstantAndWriteNode"              => "`X &&= v` is not modelled",
          "ConstantOperatorWriteNode"         => "`X += v` is not modelled",
          "ConstantOrWriteNode"               => "`X ||= v` is not modelled",
          "ConstantPathAndWriteNode"          => "a constant path assignment is not modelled",
          "ConstantPathOperatorWriteNode"     => "a constant path assignment is not modelled",
          "ConstantPathOrWriteNode"           => "a constant path assignment is not modelled",
          "ConstantPathTargetNode"            => "an assignment target is not modelled",
          "ConstantPathWriteNode"             => "a constant path assignment is not modelled",
          "ConstantTargetNode"                => "an assignment target is not modelled",
          "DefinedNode"                       => "`defined?` is not modelled",
          "EmbeddedStatementsNode"            => "an embedded expression is read through its string",
          "EmbeddedVariableNode"              => "an embedded variable is read through its string",
          "EnsureNode"                        => "`ensure` is not modelled",
          "ErrorRecoveryNode"                 => "error recovery is a parse artefact",
          "FindPatternNode"                   => "pattern matching is not modelled",
          "FlipFlopNode"                      => "flip-flop is not modelled",
          "ForNode"                           => "`for` loops are not modelled",
          "ForwardingArgumentsNode"           => "argument forwarding is not modelled",
          "ForwardingParameterNode"           => "argument forwarding is not modelled",
          "ForwardingSuperNode"               => "`super` without arguments is not modelled",
          "GlobalVariableAndWriteNode"        => "global variables are not modelled",
          "GlobalVariableOperatorWriteNode"   => "global variables are not modelled",
          "GlobalVariableOrWriteNode"         => "global variables are not modelled",
          "GlobalVariableReadNode"            => "global variables are not modelled",
          "GlobalVariableTargetNode"          => "an assignment target is not modelled",
          "GlobalVariableWriteNode"           => "global variables are not modelled",
          "HashPatternNode"                   => "pattern matching is not modelled",
          "ImaginaryNode"                     => "an imaginary number is not modelled",
          "ImplicitNode"                      => "an implicit value is not modelled",
          "ImplicitRestNode"                  => "an implicit rest is not modelled",
          "InNode"                            => "`case ... in` is not modelled",
          "IndexAndWriteNode"                 => "`x[i] &&= v` is not modelled",
          "IndexOperatorWriteNode"            => "`x[i] += v` is not modelled",
          "IndexOrWriteNode"                  => "`x[i] ||= v` is not modelled",
          "IndexTargetNode"                   => "an assignment target is not modelled",
          "InstanceVariableAndWriteNode"      => "`@x &&= v` is not modelled",
          "InstanceVariableOperatorWriteNode" => "`@x += v` is not modelled",
          "InstanceVariableOrWriteNode"       => "`@x ||= v` is not modelled",
          "InstanceVariableTargetNode"        => "an assignment target is not modelled",
          "InterpolatedMatchLastLineNode"     => "pattern matching is not modelled",
          "InterpolatedRegularExpressionNode" => "an interpolated regexp is not modelled",
          "InterpolatedXStringNode"           => "a command string is not modelled",
          "ItLocalVariableReadNode"           => "`it` is read through its block",
          "KeywordRestParameterNode"          => "a parameter list is read through its method",
          "LambdaNode"                        => "`->` is not modelled",
          "LocalVariableAndWriteNode"         => "`x &&= v` is not modelled",
          "LocalVariableOperatorWriteNode"    => "`x += v` is not modelled",
          "LocalVariableOrWriteNode"          => "`x ||= v` is not modelled",
          "LocalVariableTargetNode"           => "an assignment target is not modelled",
          "MatchLastLineNode"                 => "pattern matching is not modelled",
          "MatchPredicateNode"                => "pattern matching is not modelled",
          "MatchRequiredNode"                 => "pattern matching is not modelled",
          "MatchWriteNode"                    => "pattern matching is not modelled",
          "MultiTargetNode"                   => "multiple assignment is not modelled",
          "MultiWriteNode"                    => "multiple assignment is not modelled",
          "NextNode"                          => "`next` is not modelled",
          "NoBlockParameterNode"              => "a parameter list is read through its method",
          "NoKeywordsParameterNode"           => "a parameter list is read through its method",
          "NumberedReferenceReadNode"         => "regexp back-references are not modelled",
          "OptionalKeywordParameterNode"      => "a parameter list is read through its method",
          "OptionalParameterNode"             => "a parameter list is read through its method",
          "ParametersNode"                    => "a parameter list is read through its method",
          "PinnedExpressionNode"              => "pattern matching is not modelled",
          "PinnedVariableNode"                => "pattern matching is not modelled",
          "PostExecutionNode"                 => "`END` is not modelled",
          "PreExecutionNode"                  => "`BEGIN` is not modelled",
          "RationalNode"                      => "a rational number is not modelled",
          "RedoNode"                          => "`redo` is not modelled",
          "RequiredKeywordParameterNode"      => "a parameter list is read through its method",
          "RequiredParameterNode"             => "a parameter list is read through its method",
          "RescueModifierNode"                => "`expr rescue fallback` is not modelled",
          "RescueNode"                        => "a rescue clause is read through its `begin`",
          "RestParameterNode"                 => "a parameter list is read through its method",
          "RetryNode"                         => "`retry` is not modelled",
          "ShareableConstantNode"             => "a shareable constant is a compiler artefact",
          "SingletonClassNode"                => "`class << self` is not modelled",
          "SourceEncodingNode"                => "`__ENCODING__` is not modelled",
          "SourceFileNode"                    => "`__FILE__` is not modelled",
          "SourceLineNode"                    => "`__LINE__` is not modelled",
          "SplatNode"                         => "a splat argument is not modelled",
          "SuperNode"                         => "`super` is not modelled",
          "UndefNode"                         => "`undef` is not modelled",
          "UntilNode"                         => "`until` is not modelled",
          "WhenNode"                          => "a `when` clause is read through its `case`",
          "WhileNode"                         => "`while` is not modelled",
          "XStringNode"                       => "a command string is not modelled",
          "YieldNode"                         => "`yield` is not modelled",
        }

        # What a cutoff says about a node the adapter does not translate.
        def reason(name : String) : String
          UNSUPPORTED[name]? || "#{name} is not translated yet"
        end

        # The nodes the adapter is expected to name, so a spec can prove the
        # two sets cover prism.  Reading the adapter is the least fragile way
        # to keep one source of truth: a name the adapter stops mentioning
        # reappears as a gap instead of a stale entry here.
        def handled(adapter_source : String) : Set(String)
          Set(String).new(adapter_source.scan(/"(\w+Node)"/).map(&.[1]))
        end

        def node_types : Array(String)
          NodeTable::DEFINITIONS.map(&.name)
        end
      end
    end
  end
end
