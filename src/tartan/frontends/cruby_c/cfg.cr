require "json"
require "./low_ir"

module Tartan
  module Frontends
    module CrubyC
      # Type facts carried along every edge of a function's control flow graph
      # and met at every join: a fact says a variable holds a type (`positive`)
      # or does not hold it on the path reaching a program point.
      #
      # The analysis is a forward must dataflow. A fact survives a join only
      # when every incoming path carries it, and diverging paths drop it. That
      # keeps the audit's preference for false negatives over false positives
      # while letting a guard survive where all paths establish it.
      module Cfg
        extend self

        # One variable/type fact on a path.
        struct Fact
          getter variable : String
          getter type : String
          getter? positive : Bool

          def initialize(@variable : String, @type : String, @positive : Bool)
          end

          def key : String
            "#{@variable}\u0000#{@type}"
          end

          def to_path_fact : PathFact
            PathFact.new(@variable, @type, @positive)
          end
        end

        # The facts that hold on every path reaching a program point.
        class State
          getter facts : Hash(String, Fact)

          def initialize(@facts : Hash(String, Fact) = {} of String => Fact)
          end

          def dup : State
            State.new(@facts.dup)
          end

          # Facts in a stable order so JSON output does not depend on hashing.
          def list : Array(PathFact)
            result = @facts.values.map(&.to_path_fact)
            result.sort_by! { |fact| {fact.variable, fact.type, fact.positive? ? 0 : 1} }
            result
          end

          # A positive guard asserts the type and withdraws the positive
          # facts for other types (a value has a single type) and the negative
          # fact for this type; negative facts for other types stay, so
          # `not array` and `string` can coexist. A negative guard withdraws
          # only the positive fact for the type it excludes.
          def apply(variable : String, type : String, positive : Bool) : Nil
            key = key_for(variable, type)
            if positive
              @facts.reject! do |_, fact|
                fact.variable == variable && (fact.positive? || fact.type == type)
              end
              @facts[key] = Fact.new(variable, type, true)
            else
              @facts.delete(key)
              @facts[key] = Fact.new(variable, type, false)
            end
          end

          # An assignment replaces the variable's value: facts about the old
          # value, including facts on paths through it (`s->field`, `*p`,
          # `arr[0]`), no longer hold.
          def assign(variable : String) : Nil
            @facts.reject! { |_, fact| depends_on?(fact.variable, variable) }
          end

          # Meet two states: keep only facts present in both with the same
          # polarity. Diverging paths drop the fact.
          def meet(other : State) : State
            result = State.new
            facts.each do |key, fact|
              result.keep(fact) if other.facts[key]? == fact
            end
            result
          end

          def keep(fact : Fact) : Nil
            @facts[fact.key] = fact
          end

          def ==(other : State) : Bool
            facts == other.facts
          end

          private def key_for(variable : String, type : String) : String
            "#{variable}\u0000#{type}"
          end

          private def depends_on?(path : String, variable : String) : Bool
            stripped = path
            while stripped.starts_with?("*")
              stripped = stripped.lchop("*")
            end
            stripped == variable ||
              stripped.starts_with?("#{variable}->") ||
              stripped.starts_with?("#{variable}.") ||
              stripped.starts_with?("#{variable}[")
          end
        end

        # One edge: where it goes and how the source node's guard applies to
        # the path (0 unchanged, 1 guard, 2 negated guard).
        struct Edge
          getter to : Node
          getter polarity : Int32
          getter guard : NamedTuple(name: String, variable: String, type: String, positive: Bool)?

          def initialize(@to : Node, @polarity : Int32, @guard : NamedTuple(name: String, variable: String, type: String, positive: Bool)? = nil)
          end
        end

        # A program point. `guard` is the condition guard an `if`/`while`
        # asserts when its edge polarity is 1.
        class Node
          getter id : Int32
          getter kind : String
          getter ast : JSON::Any?
          # `guard` applies on the node's edges by polarity (branches and
          # loops); `post_guard` applies to every path that leaves the node
          # after its statement ran (guard calls, factory assignments).
          # `kill_all` and `killed` are writes the CFG cannot name exactly.
          property guard : NamedTuple(name: String, variable: String, type: String, positive: Bool)?
          property post_guard : NamedTuple(name: String, variable: String, type: String, positive: Bool)?
          property access : LowFieldAccess?
          property check : LowCheck?
          property? kill_all : Bool
          property killed : Array(String)
          # A guard from a conjunction holds on the true edge, but its negation
          # does not hold on the false edge (the other operand may be false).
          property? negate_guard : Bool
          getter successors : Array(Edge)

          def initialize(@id : Int32, @kind : String, @ast : JSON::Any? = nil,
                         @guard : NamedTuple(name: String, variable: String, type: String, positive: Bool)? = nil)
            @successors = [] of Edge
            @kill_all = false
            @killed = [] of String
            @negate_guard = true
          end
        end

        # The result of analyzing one function body.
        class Result
          getter accesses : Array(LowFieldAccess)
          getter checks : Array(LowCheck)
          getter cutoffs : Array(IR::CutoffEvent)
          getter calls : Array(LowCall)
          getter exit_facts : Array(PathFact)

          def initialize(@accesses : Array(LowFieldAccess), @checks : Array(LowCheck),
                         @cutoffs : Array(IR::CutoffEvent), @calls : Array(LowCall) = [] of LowCall,
                         @exit_facts : Array(PathFact) = [] of PathFact)
          end
        end

        alias Mutation = NamedTuple(all: Bool, variables: Array(String))

        # Support the parser passes in. Keeping the AST readers there means
        # guard recognition has one definition in the codebase.
        class Hooks
          property guard_for : Proc(JSON::Any, NamedTuple(name: String, variable: String, type: String, positive: Bool)?)?
          # Called for a call statement; the guard it represents, or nil.
          property call_guard : Proc(LowCall, NamedTuple(name: String, variable: String, type: String, positive: Bool)?)?
          # Build the LowCall for a CallExpr AST node.
          property call_for : Proc(Hash(String, JSON::Any), JSON::Any, LowCall?)?
          # The callee name of a CallExpr object.
          property call_name : Proc(Hash(String, JSON::Any), String?)?
          # The access operation for a callee name, or nil.
          property access_operation : Proc(String, String?)?
          property call_variable : Proc(Hash(String, JSON::Any), String?)?
          # The source span for an AST node.
          property span : Proc(JSON::Any, IR::SourceSpan)?

          def guard_for(node : JSON::Any) : NamedTuple(name: String, variable: String, type: String, positive: Bool)?
            @guard_for.try(&.call(node))
          end

          def call_guard(call : LowCall) : NamedTuple(name: String, variable: String, type: String, positive: Bool)?
            @call_guard.try(&.call(call))
          end

          def call_for(object : Hash(String, JSON::Any), node : JSON::Any) : LowCall?
            @call_for.try(&.call(object, node))
          end

          def call_name(object : Hash(String, JSON::Any)) : String?
            @call_name.try(&.call(object))
          end

          def access_operation(name : String) : String?
            @access_operation.try(&.call(name))
          end

          def call_variable(object : Hash(String, JSON::Any)) : String?
            @call_variable.try(&.call(object))
          end

          def span(node : JSON::Any) : IR::SourceSpan
            @span.try(&.call(node)) || IR::SourceSpan.new("<unknown>", 1, 1, 1, 1)
          end

          # Variables the AST node assigns anywhere inside it.
          property assigned_of : Proc(JSON::Any, Array(String))?
          # True when the statement is a call that does not return.
          property noreturn : Proc(JSON::Any, Bool)?
          # True when the AST node writes through a pointer, array element or
          # struct field, which may alias any tracked local.
          property indirect_write : Proc(JSON::Any, Bool)?
          # True when a condition guard can be negated on its false edge.
          property guard_negates : Proc(JSON::Any, Bool)?
          # Variables or all facts invalidated by a call's pointer arguments.
          property call_mutation : Proc(Hash(String, JSON::Any), JSON::Any, Mutation?)?
          # A guard a plain statement establishes after it runs: a string
          # factory assignment or a guard call statement.
          property statement_guard : Proc(JSON::Any, NamedTuple(name: String, variable: String, type: String, positive: Bool)?)?
          # The guard a switch case label asserts for the switched variable.
          property case_type : Proc(JSON::Any, String?)?
          # The variable a switch condition switches on.
          property switch_variable : Proc(JSON::Any?, String?)?

          def assigned(node : JSON::Any) : Array(String)
            @assigned_of.try(&.call(node)) || [] of String
          end

          def noreturn?(node : JSON::Any) : Bool
            @noreturn.try(&.call(node)) || false
          end

          def indirect_write?(node : JSON::Any) : Bool
            @indirect_write.try(&.call(node)) || false
          end

          def guard_negates?(node : JSON::Any) : Bool
            hook = @guard_negates
            hook ? hook.call(node) : true
          end

          def call_mutation(object : Hash(String, JSON::Any), node : JSON::Any) : Mutation?
            @call_mutation.try(&.call(object, node))
          end

          def statement_guard(node : JSON::Any) : NamedTuple(name: String, variable: String, type: String, positive: Bool)?
            @statement_guard.try(&.call(node))
          end

          def case_type(node : JSON::Any) : String?
            @case_type.try(&.call(node))
          end

          def switch_variable(node : JSON::Any?) : String?
            @switch_variable.try(&.call(node))
          end
        end

        # Analyze one function body: build its control flow graph, solve the
        # must dataflow and record the facts on every access and check.
        def analyze(body : JSON::Any, hooks : Hooks, function_name : String = "<function>") : Result
          graph = Graph.new(hooks)
          graph.build(body, function_name)
          graph.result
        end

        # Builds the control flow graph of one function and runs the dataflow.
        class Graph
          getter accesses : Array(LowFieldAccess)
          getter checks : Array(LowCheck)
          getter cutoffs : Array(IR::CutoffEvent)
          getter calls : Array(LowCall)

          @nodes : Array(Node)
          @states : Hash(Int32, State)
          @worklist : Array(Node)
          @next_id : Int32
          @labels : Hash(String, Node)
          @gotos : Array(Node)
          @breaks : Array(Node)
          @continues : Array(Node)
          @assigned : Hash(Int32, Array(String))
          @entry : Node?
          @exit : Node?
          @hooks : Hooks
          @function_name : String = "<function>"

          def initialize(@hooks : Hooks)
            @nodes = [] of Node
            @states = {} of Int32 => State
            @worklist = [] of Node
            @accesses = [] of LowFieldAccess
            @checks = [] of LowCheck
            @cutoffs = [] of IR::CutoffEvent
            @calls = [] of LowCall
            @next_id = 0
            @labels = {} of String => Node
            @gotos = [] of Node
            @breaks = [] of Node
            @continues = [] of Node
            @assigned = {} of Int32 => Array(String)
            @entry = nil
            @exit = nil
          end

          # --- building -----------------------------------------------------

          def build(body : JSON::Any, function_name : String = "<function>") : Nil
            @function_name = function_name
            entry = anchor(nil)
            @entry = entry
            exit_node = anchor(nil)
            @exit = exit_node
            exits = chain([entry], [body])
            exits.each { |node| node.successors << Edge.new(exit_node, 0) }
            resolve_gotos
            solve
          end

          # Chain statements after every node in `current`; returns the nodes
          # that can fall through past the last statement.
          private def chain(current : Array(Node), statements : Array(JSON::Any)) : Array(Node)
            nodes = current
            statements.each do |statement|
              nodes = chain_statement(nodes, statement)
            end
            nodes
          end

          private def chain_statement(current : Array(Node), node : JSON::Any) : Array(Node)
            object = node.as_h? || return current

            case object["kind"]?.try(&.as_s?)
            when "IfStmt"                         then chain_if(current, object)
            when "SwitchStmt"                     then chain_switch(current, object)
            when "WhileStmt", "ForStmt", "DoStmt" then chain_loop(current, object)
            when "LabelStmt"                      then chain_label(current, object)
            when "ReturnStmt"                     then chain_return(current, object)
            when "BreakStmt"                      then chain_break(current)
            when "ContinueStmt"                   then chain_continue(current)
            when "GotoStmt"                       then chain_goto(current, object)
            when "CompoundStmt"                   then chain(current, children_of(object))
            else                                       chain_leaf(current, node, object)
            end
          end

          private def chain_leaf(current : Array(Node), node : JSON::Any, object : Hash(String, JSON::Any)) : Array(Node)
            point = anchor(node)
            current.each { |prev| prev.successors << Edge.new(point, 0) }
            @assigned[point.id] = @hooks.assigned(node)
            point.kill_all = true if @hooks.indirect_write?(node)
            frontier = if object["kind"]?.try(&.as_s?) == "CallExpr"
                         classify_call(point, node, object)
                         point
                       else
                         record_expression_calls(point, node)
                       end
            if guard = @hooks.statement_guard(node)
              point.post_guard = guard
            end
            # A call that never returns (rb_raise and friends) ends the path:
            # statements after it are reachable only through another branch
            # that does return.
            return [] of Node if @hooks.noreturn?(node)
            [frontier]
          end

          # Classify every call inside an expression, in source order, as a
          # check or an access at the point the expression is evaluated. Each
          # call becomes its own point on the edge out and the last point is
          # returned so the next statement follows it.
          private def record_expression_calls(point : Node, node : JSON::Any) : Node
            calls = [] of JSON::Any
            object = node.as_h? || return point
            children_of(object).each { |child| each_call_of(child, calls) }
            calls.each do |call|
              object = call.as_h? || next
              sub = anchor(call)
              @assigned[sub.id] = @hooks.assigned(call)
              point.successors << Edge.new(sub, 0)
              classify_call(sub, call, object)
              point = sub
            end
            point
          end

          private def each_call_of(node : JSON::Any, calls : Array(JSON::Any)) : Nil
            object = node.as_h? || return
            kind = object["kind"]?.try(&.as_s?)
            return if kind.in?({"IfStmt", "SwitchStmt", "WhileStmt", "ForStmt", "DoStmt", "CompoundStmt", "LabelStmt", "ReturnStmt", "BreakStmt", "ContinueStmt", "GotoStmt", "CaseStmt", "DefaultStmt"})
            calls << node if kind == "CallExpr"
            children_of(object).each { |child| each_call_of(child, calls) }
          end

          private def classify_call(point : Node, node : JSON::Any, object : Hash(String, JSON::Any)) : Nil
            call = @hooks.call_for(object, node)
            return unless call
            @calls << call
            apply_call_mutation(point, object, node)
            if operation = @hooks.access_operation(call.name)
              access = LowFieldAccess.new(operation, call.variable, call.span, [] of PathFact)
              point.access = access
              @accesses << access
              return
            end
            guard = @hooks.call_guard(call)
            return unless guard
            check = LowCheck.new(call.name, call.variable, call.span, [] of PathFact)
            point.check = check
            @checks << check
            point.post_guard = guard
          end

          private def apply_call_mutation(point : Node, object : Hash(String, JSON::Any), node : JSON::Any) : Nil
            mutation = @hooks.call_mutation(object, node) || return
            if mutation[:all]
              point.kill_all = true
            else
              point.killed.concat(mutation[:variables])
            end
          end

          private def anchor(node : JSON::Any?) : Node
            value = Node.new(@next_id, "anchor", node)
            @next_id += 1
            @nodes << value
            value
          end

          private def chain_if(current : Array(Node), object : Hash(String, JSON::Any)) : Array(Node)
            children = children_of(object)
            condition = children[0]?
            branch = anchor(condition)
            current.each { |prev| prev.successors << Edge.new(branch, 0) }
            branch.guard = condition.try { |cond| @hooks.guard_for(cond) }
            if condition
              branch.negate_guard = @hooks.guard_negates?(condition)
              condition_calls(branch, condition)
              apply_condition_effects(branch, condition)
            end
            then_head = anchor(nil)
            else_head = anchor(nil)
            branch.successors << Edge.new(then_head, 1)
            branch.successors << Edge.new(else_head, 2)
            then_exits = branch_chain(then_head, children[1]?)
            else_exits = branch_chain(else_head, children[2]?)
            join = anchor(nil)
            (then_exits + else_exits).each { |exit_node| exit_node.successors << Edge.new(join, 0) }
            [join]
          end

          # Chain an optional branch body after its head; an absent arm
          # (no `else`) falls straight through from the head.
          private def branch_chain(head : Node, body : JSON::Any?) : Array(Node)
            return [head] unless body
            chain([head], [body])
          end

          # Guard calls inside a condition (`if (RB_TYPE_P(x, T_ARRAY))`) are
          # checks on the path that evaluates the condition. The first one
          # also seeds the branch guard unless the condition itself gives one.
          private def condition_calls(branch : Node, condition : JSON::Any) : Nil
            found = [] of NamedTuple(name: String, variable: String, type: String, positive: Bool)
            each_call(condition) do |call|
              object = call.as_h? || next
              low = @hooks.call_for(object, call) || next
              if guard = @hooks.call_guard(low)
                found << guard
              end
            end
            first = found.first? || return
            check = LowCheck.new(first[:name], first[:variable], @hooks.span(condition), [] of PathFact)
            branch.check = check
            @checks << check
          end

          private def each_call(node : JSON::Any, &block : JSON::Any -> Nil) : Nil
            object = node.as_h? || return
            block.call(node) if object["kind"]?.try(&.as_s?) == "CallExpr"
            children_of(object).each { |child| each_call(child, &block) }
          end

          private def chain_switch(current : Array(Node), object : Hash(String, JSON::Any)) : Array(Node)
            children = children_of(object)
            condition = children[0]?
            branch = anchor(condition)
            current.each { |prev| prev.successors << Edge.new(branch, 0) }
            condition.try { |cond| apply_condition_effects(branch, cond) }
            variable = @hooks.switch_variable(condition)
            join = anchor(nil)
            body = children[1]?.try(&.as_h?)
            unless body
              branch.successors << Edge.new(join, 0)
              return [join]
            end
            @breaks << join
            fallthrough = [] of Node
            each_child(body) do |item|
              fallthrough = switch_item(fallthrough, item, branch, variable)
            end
            fallthrough.each { |exit_node| exit_node.successors << Edge.new(join, 0) }
            @breaks.pop
            [join]
          end

          # One item of a switch body. A case label starts a path from the
          # switch test (with the label's type fact on that edge only) and
          # from any fallthrough of the previous case, which skips the test.
          private def switch_item(fallthrough : Array(Node), item : JSON::Any, branch : Node, variable : String?) : Array(Node)
            item_object = item.as_h? || return fallthrough
            kind = item_object["kind"]?.try(&.as_s?)
            unless kind.in?({"CaseStmt", "DefaultStmt"})
              return chain(fallthrough, [item])
            end
            point = anchor(item)
            guard = variable && (type = @hooks.case_type(item)) ? {name: "switch_label", variable: variable, type: type, positive: true} : nil
            branch.successors << Edge.new(point, 0, guard)
            fallthrough.each { |exit_node| exit_node.successors << Edge.new(point, 0) }
            statements = label_statements(item_object, kind)
            statements.empty? ? [point] : chain([point], statements)
          end

          private def label_statements(object : Hash(String, JSON::Any), kind : String?) : Array(JSON::Any)
            children = children_of(object)
            kind == "CaseStmt" ? (children[1..]? || [] of JSON::Any) : children
          end

          private def chain_loop(current : Array(Node), object : Hash(String, JSON::Any)) : Array(Node)
            kind = object["kind"]?.try(&.as_s?) || ""
            condition, body = loop_parts(kind, children_of(object))
            head = anchor(condition)
            current.each { |prev| prev.successors << Edge.new(head, 0) }
            join = anchor(nil)
            body_head = anchor(nil)
            if kind == "DoStmt"
              head.successors << Edge.new(body_head, 0)
              set_loop_guard(head, condition)
              loop_body(head, body_head, body, join)
              head.successors << Edge.new(join, 2)
            else
              set_loop_guard(head, condition)
              head.successors << Edge.new(body_head, 1)
              head.successors << Edge.new(join, 2)
              loop_body(head, body_head, body, join)
            end
            [join]
          end

          private def set_loop_guard(head : Node, condition : JSON::Any?) : Nil
            return unless condition
            head.guard = @hooks.guard_for(condition)
            head.negate_guard = @hooks.guard_negates?(condition)
            apply_condition_effects(head, condition)
          end

          # Chain the loop body and route its exits back to the loop head;
          # `break` leaves to the join and `continue` goes to the head.
          private def loop_body(head : Node, body_head : Node, body : JSON::Any?, join : Node) : Nil
            @breaks.push(join)
            @continues.push(head)
            exits = branch_chain(body_head, body)
            @breaks.pop
            @continues.pop
            exits.each { |exit_node| exit_node.successors << Edge.new(head, 0) }
          end

          private def loop_parts(kind : String, children : Array(JSON::Any)) : {JSON::Any?, JSON::Any?}
            case kind
            when "WhileStmt" then {children[0]?, children[1]?}
            when "DoStmt"    then {children[1]?, children[0]?}
            else                  {children[2]?, children.find { |child| child.as_h?.try(&.["kind"]?.try(&.as_s?)) == "CompoundStmt" }}
            end
          end

          private def chain_label(current : Array(Node), object : Hash(String, JSON::Any)) : Array(Node)
            point = anchor(JSON::Any.new(object))
            current.each { |prev| prev.successors << Edge.new(point, 0) }
            if name = object["name"]?.try(&.as_s?)
              @labels[name] = point
              if decl = object["declId"]?.try(&.as_s?)
                @labels["id:#{decl}"] = point
              end
            end
            statements = children_of(object)
            return [point] if statements.empty?
            chain([point], statements)
          end

          private def chain_return(current : Array(Node), object : Hash(String, JSON::Any)) : Array(Node)
            halt = anchor(nil)
            current.each { |prev| prev.successors << Edge.new(halt, 0) }
            frontier = record_expression_calls(halt, JSON::Any.new(object))
            if target = @exit
              frontier.successors << Edge.new(target, 0)
            end
            [] of Node
          end

          private def chain_break(current : Array(Node)) : Array(Node)
            target = @breaks.last?
            current.each { |prev| prev.successors << Edge.new(target, 0) if target }
            [] of Node
          end

          private def chain_continue(current : Array(Node)) : Array(Node)
            target = @continues.last?
            current.each { |prev| prev.successors << Edge.new(target, 0) if target }
            [] of Node
          end

          private def chain_goto(current : Array(Node), object : Hash(String, JSON::Any)) : Array(Node)
            goto = anchor(JSON::Any.new(object))
            current.each { |prev| prev.successors << Edge.new(goto, 0) }
            @gotos << goto
            [] of Node
          end

          # --- resolution and dataflow --------------------------------------

          private def resolve_gotos : Nil
            @gotos.each do |goto|
              object = goto.ast.try(&.as_h?) || next
              decl = object["targetLabelDeclId"]?.try(&.as_s?)
              target = decl.try { |id| @labels["id:#{id}"]? }
              if target
                goto.successors << Edge.new(target, 0)
              elsif name = object["label"]?.try(&.as_s?)
                if named = @labels[name]?
                  goto.successors << Edge.new(named, 0)
                end
              end
            end
          end

          private def solve : Nil
            entry = @entry || return
            @states[entry.id] = State.new
            @worklist = [entry]
            until @worklist.empty?
              node = @worklist.pop
              propagate(node)
            end
            collect_join_cutoffs
          end

          # A join that loses a fact: several paths meet at a node and some
          # of them carry a type fact the others do not, so the joined state
          # drops it. That is the point where the audit stops trusting a
          # guard, so it is reported as a cutoff instead of a silent loss.
          private def collect_join_cutoffs : Nil
            incoming = collect_incoming
            @nodes.each do |node|
              paths = incoming[node.id]?
              merged = @states[node.id]?
              next unless paths && merged && paths.size > 1
              lost = lost_facts(paths, merged)
              cutoff_for_join(node, lost) unless lost.empty?
            end
          end

          # The states each edge delivers to its target, as the dataflow
          # would compute them.
          private def collect_incoming : Hash(Int32, Array(State))
            incoming = {} of Int32 => Array(State)
            @nodes.each do |node|
              state = @states[node.id]?
              next unless state
              node.successors.each do |edge|
                (incoming[edge.to.id] ||= [] of State) << edge_state(state, node, edge)
              end
            end
            incoming
          end

          private def edge_state(state : State, node : Node, edge : Edge) : State
            carried = apply_polarity(state, node, edge.polarity)
            return carried unless guard = edge.guard
            carried = carried.dup
            carried.apply(guard[:variable], guard[:type], guard[:positive])
            carried
          end

          # Facts some incoming path carries but the joined state does not:
          # the guards the join had to drop.
          private def lost_facts(paths : Array(State), merged : State) : Array(Fact)
            lost = [] of Fact
            paths.each do |path|
              path.facts.each do |key, fact|
                next if merged.facts[key]? == fact
                lost << fact unless lost.any? { |seen| seen.key == key && seen.positive? == fact.positive? }
              end
            end
            lost
          end

          # One cutoff per join node that loses facts, named by the kind of
          # join so a reviewer can find it in the C source.
          private def cutoff_for_join(node : Node, lost : Array(Fact)) : Nil
            return unless ast = node.ast
            message = join_message(node, lost)
            @cutoffs << IR::CutoffEvent.new(IR::CutoffReason::UnsupportedSyntax, @function_name, message, @hooks.span(ast))
          end

          private def join_message(node : Node, lost : Array(Fact)) : String
            object = node.ast.try(&.as_h?)
            kind = object.try(&.["kind"]?.try(&.as_s?))
            facts = lost.map { |fact| "#{fact.variable} #{fact.positive? ? "is" : "is not"} #{fact.type}" }
            facts.uniq!
            text = facts.join(", ")
            if kind == "LabelStmt"
              "goto label #{object.try(&.["name"]?.try(&.as_s?)) || "label"} joins paths with unknown type facts (#{text})"
            elsif kind.in?({"CaseStmt", "DefaultStmt"})
              "fallthrough into a case label joins paths with different type guards (#{text})"
            else
              "join drops the fact that #{text} on every path"
            end
          end

          private def propagate(node : Node) : Nil
            state = @states[node.id]? || return
            after = step(node, state)
            node.successors.each do |edge|
              carried = edge_state(after, node, edge)
              previous = @states[edge.to.id]?
              merged = previous ? previous.meet(carried) : carried
              next if previous && merged == previous
              @states[edge.to.id] = merged
              @worklist << edge.to
            end
          end

          # The state leaving a node, and the facts recorded on it.
          private def step(node : Node, state : State) : State
            after = state.dup
            facts = after.list
            if access = node.access
              access.facts.clear
              facts.each { |fact| access.facts << fact }
            end
            if check = node.check
              check.facts.clear
              facts.each { |fact| check.facts << fact }
            end
            (@assigned[node.id]? || [] of String).each { |variable| after.assign(variable) }
            if node.kill_all?
              after = State.new
            else
              node.killed.each { |variable| after.assign(variable) }
            end
            # A guard the statement establishes is about the value after the
            # assignment and mutation, so it applies last.
            if guard = node.post_guard
              after.apply(guard[:variable], guard[:type], guard[:positive])
            end
            after
          end

          # Calls and indirect writes inside a condition run on the branch
          # point. A condition that can write through a pointer invalidates
          # facts before the branch guard is applied, so the guard is dropped
          # too: its evaluation order relative to the write is not modelled.
          private def apply_condition_effects(point : Node, condition : JSON::Any) : Nil
            assigned = @hooks.assigned(condition)
            @assigned[point.id] = assigned unless assigned.empty?
            invalidated = @hooks.indirect_write?(condition)
            point.kill_all = true if invalidated
            each_call(condition) do |call|
              object = call.as_h? || next
              mutation = @hooks.call_mutation(object, call) || next
              if mutation[:all]
                point.kill_all = true
                invalidated = true
              else
                point.killed.concat(mutation[:variables])
                invalidated = true unless mutation[:variables].empty?
              end
            end
            point.guard = nil if invalidated
          end

          private def apply_polarity(state : State, node : Node, polarity : Int32) : State
            result = state.dup
            return result if polarity == 0
            guard = node.guard
            return result unless guard
            return result if polarity == 2 && !node.negate_guard?
            positive = polarity == 1 ? guard[:positive] : !guard[:positive]
            result.apply(guard[:variable], guard[:type], positive)
            result
          end

          private def children_of(object : Hash(String, JSON::Any)) : Array(JSON::Any)
            object["inner"]?.try(&.as_a?) || [] of JSON::Any
          end

          private def each_child(object : Hash(String, JSON::Any), &block : JSON::Any -> Nil) : Nil
            children_of(object).each { |child| block.call(child) }
          end

          def result : Result
            exit_facts = @exit.try { |exit| @states[exit.id]?.try(&.list) } || [] of PathFact
            Result.new(@accesses, @checks, @cutoffs, @calls, exit_facts)
          end
        end
      end
    end
  end
end
