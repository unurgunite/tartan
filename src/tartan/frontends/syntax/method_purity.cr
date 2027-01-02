require "./nodes"

module Tartan
  module Frontends
    module Syntax
      # Which methods in one file leave instance variables alone.
      #
      # A call without a receiver can reach a method defined later in the same
      # file, so the translator cannot know its effects while translating one
      # method at a time.  This pass walks every body first and marks a method
      # mutating when it writes an instance variable or a global, calls a
      # setter, reaches a call it cannot resolve to another non-mutating method
      # in this file, passes `self` out as an argument, or contains a construct
      # the analysis does not model.  Only methods left unmarked count as pure.
      module MethodPurity
        extend self

        # The pure method keys, in `<owner>/<name>/<arity>/<class_method>` form.
        def resolve(defs : Array(Tuple(DefNode, String?))) : Set(String)
          Analysis.new(defs).pure_keys
        end

        def key(owner : String?, name : String, arity : Int32, class_method : Bool) : String
          "#{owner}/#{name}/#{arity}/#{class_method}"
        end

        private class Analysis
          def initialize(defs : Array(Tuple(DefNode, String?)))
            @methods = Hash(String, Tuple(DefNode, String?)).new(initial_capacity: defs.size)
            defs.each do |node, owner|
              @methods[MethodPurity.key(owner, node.name, node.params.size, node.class_method?)] = {node, owner}
            end
            @mutating = Set(String).new
            @owner = nil.as(String?)
            @class_method = false
          end

          def pure_keys : Set(String)
            loop do
              changed = false
              @methods.each do |method_key, entry|
                next if @mutating.includes?(method_key)
                node, owner = entry
                @owner = owner
                @class_method = node.class_method?
                if node.body.nil? || mutates?(node.body)
                  @mutating << method_key
                  changed = true
                end
              end
              break unless changed
            end
            @methods.keys.reject { |method_key| @mutating.includes?(method_key) }.to_set
          end

          private def mutates?(node : Node?) : Bool
            case node
            when Nil
              false
            when IvarWriteNode, GlobalWriteNode, ConstantWriteNode, UnsupportedNode, ModuleNode, ClassNode, DefNode
              true
            when OpAssignNode
              op_assign_mutates?(node)
            when CallNode
              call_mutates?(node)
            else
              mutates_children?(node)
            end
          end

          private def op_assign_mutates?(node : OpAssignNode) : Bool
            return true unless node.target.local?
            return true if node.kind.operator?
            mutates?(node.value)
          end

          private def mutates_children?(node : Node) : Bool
            case node
            when IvarReadNode, GlobalReadNode, ConstantReadNode, ConstantPathNode, VarNode, LitNode, SelfNode, NopNode
              false
            when BlockNode
              mutates?(node.body)
            when MultiAssignNode, AssignNode, TypeDeclNode, ReturnNode
              mutates?(node.value)
            when IsANode
              mutates?(node.subject)
            when LoopNode, SeqNode, IfNode, ConstructNode, CaseNode, WhenNode, RescueNode
              mutates_structured?(node)
            else
              true
            end
          end

          private def mutates_structured?(
            node : LoopNode | SeqNode | IfNode | ConstructNode | CaseNode | WhenNode | RescueNode,
          ) : Bool
            case node
            when LoopNode
              any_mutates?([node.condition, node.body])
            when SeqNode
              any_mutates?(node.nodes)
            when IfNode
              any_mutates?([node.cond, node.then_node, node.else_node].compact)
            when ConstructNode
              any_mutates?(node.args)
            when RescueNode
              any_mutates?([node.body, node.rescue_body])
            else
              mutates_arms?(node)
            end
          end

          private def mutates_arms?(node : CaseNode | WhenNode) : Bool
            case node
            when CaseNode
              mutates?(node.subject) ||
                node.whens.any? { |arm| mutates?(arm) } ||
                mutates?(node.else_node)
            when WhenNode
              any_mutates?(node.conditions) || mutates?(node.body)
            else
              true
            end
          end

          private def any_mutates?(nodes : Array(Node)) : Bool
            nodes.any? { |child| mutates?(child) }
          end

          private def call_mutates?(node : CallNode) : Bool
            return true if setter_call?(node)
            same_class = node.receiver.nil? || node.receiver.is_a?(SelfNode)
            return true unless same_class
            callee_key = MethodPurity.key(@owner, node.name, node.args.size, @class_method)
            return true unless @methods.has_key?(callee_key)
            return true if @mutating.includes?(callee_key)
            return true if node.args.any? { |arg| mentions_self?(arg) }
            return true if node.args.any? { |arg| mutates?(arg) }
            if block = node.block
              return true if mentions_self?(block) || mutates?(block)
            end
            false
          end

          private def setter_call?(node : CallNode) : Bool
            node.name.matches?(/\A[A-Za-z_]\w*=\z/)
          end

          # Whether an expression mentions `self` as a value, rather than only as
          # the receiver of a call, so `helper(self)` is treated as handing the
          # object to code that may write its fields.
          private def mentions_self?(node : Node?) : Bool
            case node
            when Nil
              false
            when SelfNode
              true
            when CallNode
              node.args.any? { |arg| mentions_self?(arg) } || mentions_self?(node.block)
            when BlockNode, ModuleNode, ClassNode, DefNode
              mentions_self?(node.body)
            when IvarWriteNode, GlobalWriteNode, ConstantWriteNode, AssignNode, OpAssignNode,
                 MultiAssignNode, TypeDeclNode, ReturnNode
              mentions_self?(node.value)
            when IsANode
              mentions_self?(node.subject)
            else
              mentions_self_children?(node)
            end
          end

          private def mentions_self_children?(node : Node?) : Bool
            case node
            when LoopNode
              any_mentions_self?([node.condition, node.body])
            when SeqNode
              any_mentions_self?(node.nodes)
            when IfNode
              any_mentions_self?([node.cond, node.then_node, node.else_node].compact)
            when ConstructNode
              any_mentions_self?(node.args)
            when CaseNode
              mentions_self_case?(node)
            when WhenNode
              any_mentions_self?(node.conditions) || mentions_self?(node.body)
            when RescueNode
              any_mentions_self?([node.body, node.rescue_body])
            else
              false
            end
          end

          private def mentions_self_case?(node : CaseNode) : Bool
            mentions_self?(node.subject) ||
              node.whens.any? { |arm| mentions_self?(arm) } ||
              mentions_self?(node.else_node)
          end

          private def any_mentions_self?(nodes : Array(Node)) : Bool
            nodes.any? { |child| mentions_self?(child) }
          end
        end
      end
    end
  end
end
