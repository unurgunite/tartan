require "json"

require "../../ir"
require "../../callers"

require "./parser"

module Tartan
  module Frontends
    module YARV
      # One finding: a broken ARGS_SIMPLE assumption or call metadata that
      # disagrees with the stack or a declaration.
      record Candidate,
        kind : String,
        function : String,
        file : String,
        line : Int32,
        message : String,
        repro : String do
        def to_json(json : JSON::Builder) : Nil
          json.object do
            json.field "kind", @kind
            json.field "function", @function
            json.field "file", @file
            json.field "line", @line
            json.field "message", @message
            json.field "repro", @repro
          end
        end
      end

      # Why a method could not become IR.
      class Unsupported < Exception
      end

      class Error < Exception
      end

      # A value on the bytecode stack.
      record Val, expr : IR::Expr, self_receiver : Bool = false

      # Translation state for one method.
      class State
        property stack : Array(Val)
        property locals : Hash(String, IR::Type)

        def initialize
          @stack = [] of Val
          @locals = {} of String => IR::Type
        end

        def copy : State
          copy = State.new
          copy.stack = stack.dup
          copy.locals = locals.dup
          copy
        end
      end

      # Turns one flattened dump into IR methods, cutoffs and call sites.
      class Translator
        CALL_OPS = Set.new(%w[
          send opt_send_without_block opt_plus opt_minus opt_mult opt_div opt_mod
          opt_lt opt_le opt_gt opt_ge opt_eq opt_neq opt_aref opt_aset opt_length
          opt_size opt_empty_p opt_not
        ])

        CONTROL_OPS = Set.new(%w[jump branchif branchunless branchnil])

        ARITHMETIC_MIDS = %w[+ - * / % < <= > >= == !=]

        getter methods = [] of IR::Method
        getter call_sites = [] of Syntax::CallSite
        getter manual_sites = [] of Callers::SiteResult
        getter cutoffs = [] of IR::CutoffEvent
        getter candidates = [] of Candidate
        getter instructions : Int32 = 0
        getter declarations : Contracts::Declarations::Set?

        @parents : Hash(Int32, Int32)

        def initialize(@document : Document, @declarations : Contracts::Declarations::Set?)
          @parents = build_parents
        end

        def translate : Nil
          @document.methods.each do |iseq|
            @instructions += iseq.instructions.size
            translate_method(iseq)
          rescue ex : Unsupported
            add_cutoff(iseq, ex.message || "unsupported bytecode")
          end
        end

        def symbol_for(iseq : Iseq) : String
          IR::Method.symbol_for(owner_of(iseq), iseq.name, false)
        end

        def add_cutoff(iseq : Iseq, message : String) : Nil
          @cutoffs << IR::CutoffEvent.new(
            IR::CutoffReason::UnsupportedSyntax,
            symbol_for(iseq),
            message,
            span_for(iseq),
          )
        end

        def add_candidate(iseq : Iseq, kind : String, message : String, line : Int32) : Nil
          repro = "ruby --disable-gems --dump=insns #{@document.path}"
          @candidates << Candidate.new(kind, symbol_for(iseq), iseq.path, line, message, repro)
        end

        # Records an assumption the bytecode makes that the declarations cannot
        # settle, so an undeclared operator override is visible as a cutoff.
        def add_assumption_cutoff(iseq : Iseq, message : String, line : Int32) : Nil
          line = 1 if line < 1
          @cutoffs << IR::CutoffEvent.new(
            IR::CutoffReason::MissingContract,
            symbol_for(iseq),
            message,
            IR::SourceSpan.new(iseq.path, line, 1, line, 1),
          )
        end

        def add_call_site(
          iseq : Iseq,
          owner : String?,
          class_method : Bool,
          self_receiver : Bool,
          receiver_type : IR::Type?,
          name : String,
          args : Array(IR::Type),
          block : Bool,
          line : Int32,
        ) : Nil
          @call_sites << Syntax::CallSite.new(
            iseq.path, line, 1,
            symbol_for(iseq),
            owner, class_method, self_receiver, receiver_type, name, args, block,
          )
        end

        def add_manual_site(
          iseq : Iseq,
          callee : String,
          reason : String,
          line : Int32,
          arguments : Array(Callers::ArgumentResult),
        ) : Nil
          @manual_sites << Callers::SiteResult.new(
            iseq.path, line, 1,
            symbol_for(iseq),
            callee, arguments.size, "refuted", reason, arguments,
          )
        end

        def signature_for(owner : String?, name : String, class_method : Bool) : Contracts::Declarations::Signature?
          set = @declarations
          return unless set && owner
          set.lookup(owner, name, class_method)
        end

        private def build_parents : Hash(Int32, Int32)
          parents = {} of Int32 => Int32
          @document.iseqs.each do |iseq|
            iseq.instructions.each do |insn|
              insn.operands.each do |operand|
                child = operand.as_h?.try { |hash| hash["iseq_id"]?.try(&.as_i) }
                parents[child] = iseq.id if child
              end
            end
          end
          parents
        end

        private def owner_of(iseq : Iseq) : String?
          chain = [] of String
          id = @parents[iseq.id]?
          while id
            parent = @document.find(id)
            break unless parent
            name = container_name(parent)
            chain.push(name) if name
            id = @parents[parent.id]?
          end
          chain.empty? ? nil : chain.reverse.join("::")
        end

        private def container_name(iseq : Iseq) : String?
          match = iseq.name.match(/<(?:class|module):([^>]+)>/)
          match.try(&.[1])
        end

        private def translate_method(iseq : Iseq) : Nil
          owner = owner_of(iseq)
          signature = signature_for(owner, iseq.name, false)
          params = method_params(iseq, signature)
          body = BodyTranslator.new(iseq, @document.path, owner, params, self).body
          return_type = signature.try(&.return_type) || body.static_type.normalize
          method = IR::Method.new(
            iseq.name,
            params,
            return_type,
            body,
            nil,
            span_for(iseq),
            [] of IR::Hypothesis,
            owner,
            false,
          )
          errors = IR::Validator.new(method).validate
          raise Error.new("#{symbol_for(iseq)}: invalid IR: #{errors.join("; ")}") unless errors.empty?
          @methods << method
        end

        private def method_params(iseq : Iseq, signature : Contracts::Declarations::Signature?) : Array(IR::Parameter)
          count = parameter_count(iseq)
          names = iseq.locals.first(count)
          top = IR::Type::Top.new
          names.map_with_index do |name, index|
            declared = signature.try { |sig| sig.params.find { |param| param.name == name } || sig.params[index]? }
            IR::Parameter.new(name, declared.try(&.type) || top)
          end
        end

        private def parameter_count(iseq : Iseq) : Int32
          params = iseq.params.as_h? || {} of String => JSON::Any
          lead = params["lead_num"]?.try(&.as_i) || 0
          optional = params["opt"]?.try(&.as_i) || 0
          lead + optional
        end

        private def span_for(iseq : Iseq) : IR::SourceSpan
          line = iseq.first_lineno < 1 ? 1 : iseq.first_lineno
          IR::SourceSpan.new(iseq.path, line, 1, line, 1)
        end
      end

      # One method body: a straight-line walk with structured branch folding.
      class BodyTranslator
        getter body : IR::Expr

        def initialize(
          @iseq : Iseq,
          @file : String,
          @owner : String?,
          @params : Array(IR::Parameter),
          @outer : Translator,
        )
          @phi_counter = 0
          @body = translate_body
        end

        private def translate_body : IR::Expr
          guard_supported
          state = initial_state
          stmts = [] of IR::Expr
          terminated = translate_segment(0, @iseq.instructions.size, state, stmts)
          unless terminated
            value = state.stack.pop?
            stmts << IR::Return.new(value ? value.expr : IR::Literal.new(nil))
          end
          stmts.size == 1 ? stmts[0] : IR::Seq.new(stmts)
        end

        private def guard_supported : Nil
          catch_table = @iseq.catch_table.as_a?
          unless catch_table.nil? || catch_table.empty?
            raise Unsupported.new("rescue and ensure tables are not modelled")
          end
          @iseq.instructions.each_with_index do |insn, index|
            next unless Translator::CONTROL_OPS.includes?(insn.opcode)
            target = label_target(insn)
            next if target > index
            unless loop_back_edge?(index)
              raise Unsupported.new("backward branches other than while/until are not modelled")
            end
          end
        end

        private def initial_state : State
          state = State.new
          @params.each { |param| state.locals[param.name] = param.type.normalize }
          state
        end

        private def translate_segment(
          start : Int32,
          stop : Int32,
          state : State,
          stmts : Array(IR::Expr),
        ) : Bool
          index = start
          while index < stop
            result = translate_at(index, stop, state, stmts)
            return result unless result.nil?
            index += 1
          end
          false
        end

        private def translate_at(
          index : Int32,
          stop : Int32,
          state : State,
          stmts : Array(IR::Expr),
        ) : Bool?
          insn = @iseq.instructions[index]
          case insn.opcode
          when "branchunless", "branchif"
            handle_branch(index, stop, state, stmts)
          when "jump"
            return translate_loop(index, state, stmts, stop) if loop_head(index)
            raise Unsupported.new("unstructured jumps are not modelled")
          when "leave"
            value = state.stack.pop?
            stmts << IR::Return.new(value ? value.expr : IR::Literal.new(nil))
            true
          else
            translate_step(insn, state, stmts)
            nil
          end
        end

        private def handle_branch(
          index : Int32,
          stop : Int32,
          state : State,
          stmts : Array(IR::Expr),
        ) : Bool
          insn = @iseq.instructions[index]
          condition = state.stack.pop? || raise Unsupported.new("branch condition reads an empty stack")
          raise Unsupported.new("backward branch inside a loop is not modelled") if loop_back_edge?(index)
          target = branch_target(insn, index)
          last = @iseq.instructions[target - 1]?
          unless_branch = insn.opcode == "branchunless"
          if last && last.opcode == "jump"
            join = label_target(last)
            raise Unsupported.new("break out of a loop is not modelled") if join > stop
            translate_joined_branch(index, target, join, state, stmts, condition.expr, unless_branch)
            return translate_segment(join, stop, state, stmts)
          end
          return finish_terminal_branch(index, target, stop, state, stmts, condition.expr, unless_branch) if last && last.opcode == "leave"
          translate_joined_branch(index, target, target, state, stmts, condition.expr, unless_branch)
          translate_segment(target, stop, state, stmts)
        end

        private def branch_target(insn : Instruction, index : Int32) : Int32
          target = label_target(insn)
          raise Unsupported.new("backward branches (loops) are not modelled") if target <= index
          target
        end

        # A while/until loop in Ruby 4 bytecode starts with a forward `jump`
        # to the condition block, followed by a body and a backward
        # branchif/branchunless back to the body start. The dead `putnil; pop;
        # jump condition` prefix emitted by compile_loop sits between the
        # initial jump and the body and is skipped.
        private def loop_head(index : Int32) : Int32?
          insn = @iseq.instructions[index]
          return unless insn.opcode == "jump"
          condition = label_target(insn)
          branch = loop_branch(condition)
          return unless branch
          body_start = label_target(@iseq.instructions[branch])
          return unless body_start > index && body_start <= condition
          body_start
        end

        private def loop_back_edge?(branch_index : Int32) : Bool
          @iseq.instructions.each_with_index do |candidate, index|
            next unless index < branch_index
            next unless loop_head(index)
            condition = label_target(candidate)
            return true if loop_branch(condition) == branch_index
          end
          false
        end

        private def loop_branch(condition : Int32) : Int32?
          index = condition
          while index < @iseq.instructions.size
            insn = @iseq.instructions[index]
            if insn.opcode == "branchif" || insn.opcode == "branchunless"
              target = label_target(insn)
              return index if target <= index
            end
            return if insn.opcode == "leave" || insn.opcode == "jump"
            index += 1
          end
          nil
        end

        private def translate_loop(
          index : Int32,
          state : State,
          stmts : Array(IR::Expr),
          stop : Int32,
        ) : Bool
          condition_start = label_target(@iseq.instructions[index])
          branch_index = loop_branch(condition_start) || raise Unsupported.new("loop without a back edge")
          body_start = label_target(@iseq.instructions[branch_index])
          body_state, condition_state, body_stmts =
            loop_states(body_start, condition_start, branch_index, state)
          condition = condition_state.stack.pop? || raise Unsupported.new("loop condition reads an empty stack")
          stmts << IR::Loop.new(condition.expr, wrap_exprs(body_stmts))
          merge_locals(state, body_state, condition_state)
          state.stack = condition_state.stack
          translate_segment(branch_index + 1, stop, state, stmts)
          true
        end

        # Repeats the body and condition translation with the widened entry
        # types until the locals stop growing, so a variable that depends on
        # its previous iteration reaches a fixed point instead of stopping at
        # the single-pass union. A body that keeps widening is a cutoff.
        private def loop_states(
          body_start : Int32,
          condition_start : Int32,
          branch_index : Int32,
          state : State,
        ) : {State, State, Array(IR::Expr)}
          entry = state.copy
          4.times do
            body_state, body_stmts = translate_range(body_start, condition_start, entry)
            condition_state, _condition_stmts = translate_range(condition_start, branch_index, body_state)
            widened = entry.copy
            merge_locals(widened, body_state, condition_state)
            return {body_state, condition_state, body_stmts} if same_locals?(widened.locals, entry.locals)

            entry = widened
          end
          raise Unsupported.new("loop local types did not converge")
        end

        private def translate_range(start : Int32, stop : Int32, state : State) : {State, Array(IR::Expr)}
          exprs = [] of IR::Expr
          target = state.copy
          translate_segment(start, stop, target, exprs)
          {target, exprs}
        end

        private def same_locals?(left : Hash(String, IR::Type), right : Hash(String, IR::Type)) : Bool
          return false unless left.size == right.size

          left.all? { |name, type| right[name]?.try(&.to_lean) == type.to_lean }
        end

        private def finish_terminal_branch(
          index : Int32,
          target : Int32,
          stop : Int32,
          state : State,
          stmts : Array(IR::Expr),
          condition : IR::Expr,
          unless_branch : Bool,
        ) : Bool
          translate_terminal_branch(index, target, stop, state, stmts, condition, unless_branch)
          true
        end

        # Both arms fall through to a common join offset.
        private def translate_joined_branch(
          index : Int32,
          target : Int32,
          join : Int32,
          state : State,
          stmts : Array(IR::Expr),
          condition : IR::Expr,
          unless_branch : Bool,
        ) : Nil
          fallthrough_stop = @iseq.instructions[target - 1]?.try(&.opcode) == "jump" ? target - 1 : target
          truthy_range, falsy_range = unless_branch ? { {index + 1, fallthrough_stop}, {target, join} } : { {target, join}, {index + 1, fallthrough_stop} }
          translate_arms(state, stmts, condition, truthy_range, falsy_range)
        end

        # Both arms return, so the branch is the end of the method.
        private def translate_terminal_branch(
          index : Int32,
          target : Int32,
          stop : Int32,
          state : State,
          stmts : Array(IR::Expr),
          condition : IR::Expr,
          unless_branch : Bool,
        ) : Nil
          truthy_range, falsy_range = unless_branch ? { {index + 1, target}, {target, stop} } : { {target, stop}, {index + 1, target} }
          translate_arms(state, stmts, condition, truthy_range, falsy_range)
        end

        private def translate_arms(
          state : State,
          stmts : Array(IR::Expr),
          condition : IR::Expr,
          truthy_range : Tuple(Int32, Int32),
          falsy_range : Tuple(Int32, Int32),
        ) : Nil
          base_stack = state.stack.dup
          then_stmts, then_state, then_terminated = translate_arm(state, truthy_range)
          else_stmts, else_state, else_terminated = translate_arm(state, falsy_range)
          if then_terminated || else_terminated
            raise Unsupported.new("one branch arm returns and the other continues") unless then_terminated && else_terminated
          else
            merge_stack(state, base_stack, then_state, else_state, then_stmts, else_stmts)
          end
          stmts << IR::Branch.new(IR::Predicate::Truthy, condition, wrap_exprs(then_stmts), wrap_exprs(else_stmts))
        end

        private def translate_arm(state : State, range : Tuple(Int32, Int32)) : Tuple(Array(IR::Expr), State, Bool)
          arm_state = state.copy
          arm_stmts = [] of IR::Expr
          terminated = translate_segment(range[0], range[1], arm_state, arm_stmts)
          {arm_stmts, arm_state, terminated}
        end

        private def merge_stack(
          state : State,
          base_stack : Array(Val),
          then_state : State,
          else_state : State,
          then_stmts : Array(IR::Expr),
          else_stmts : Array(IR::Expr),
        ) : Nil
          then_extra = then_state.stack[base_stack.size..]?
          else_extra = else_state.stack[base_stack.size..]?
          unless then_extra && else_extra && then_extra.size == else_extra.size
            raise Unsupported.new("branch arms leave different stack depths")
          end
          merge_values(base_stack, then_extra, else_extra, then_stmts)
          state.stack = base_stack
          merge_locals(state, then_state, else_state)
        end

        private def merge_values(
          base_stack : Array(Val),
          then_extra : Array(Val),
          else_extra : Array(Val),
          then_stmts : Array(IR::Expr),
        ) : Nil
          then_extra.each_with_index do |value, index|
            name = next_phi
            other = else_extra[index].expr
            union = IR::Type::Union.new([value.expr.static_type, other.static_type]).normalize
            then_stmts << IR::Phi.new(name, [value.expr, other])
            base_stack << Val.new(IR::Var.new(name, union))
          end
        end

        private def merge_locals(state : State, then_state : State, else_state : State) : Nil
          @iseq.locals.each do |name|
            then_type = then_state.locals[name]?
            else_type = else_state.locals[name]?
            first = then_type || else_type
            second = else_type || then_type
            next unless first && second
            state.locals[name] = IR::Type::Union.new([first, second]).normalize
          end
        end

        private def next_phi : String
          @phi_counter = (@phi_counter || 0) + 1
          "phi_#{@phi_counter}"
        end

        private def wrap_exprs(stmts : Array(IR::Expr)) : IR::Expr
          return IR::Literal.new(nil) if stmts.empty?
          stmts.size == 1 ? stmts[0] : IR::Seq.new(stmts)
        end

        private def label_target(insn : Instruction) : Int32
          operand = insn.operands.first?
          raise Unsupported.new("#{insn.opcode} without a label") unless operand
          label = YARV.symbol?(operand) || operand.as_s?
          raise Unsupported.new("#{insn.opcode} operand is not a label") unless label
          target = @iseq.labels[label]?
          raise Unsupported.new("branch target #{label} is outside the method") unless target
          target
        end

        private def translate_step(insn : Instruction, state : State, stmts : Array(IR::Expr)) : Nil
          opcode = insn.opcode
          return translate_call(insn, state) if Translator::CALL_OPS.includes?(opcode)
          return translate_local(insn, state, stmts) if opcode.starts_with?("getlocal") || opcode.starts_with?("setlocal")
          return translate_value(insn, state) if VALUE_OPS.includes?(opcode) || opcode.starts_with?("putobject")
          return translate_stack_op(insn, state) if opcode == "dup" || opcode == "pop"
          raise Unsupported.new("opcode #{opcode} is not modelled")
        end

        VALUE_OPS = %w[putnil putself putstring putchilledstring duparray newarray opt_getconstant_path]

        private def translate_local(insn : Instruction, state : State, stmts : Array(IR::Expr)) : Nil
          insn.opcode.starts_with?("getlocal") ? push_local(insn, state) : assign_local(insn, state, stmts)
        end

        private def translate_value(insn : Instruction, state : State) : Nil
          value = case insn.opcode
                  when "putobject", "putobject_INT2FIX_0_", "putobject_INT2FIX_1_"
                    literal_operand(insn)
                  when "putnil"                        then IR::Literal.new(nil)
                  when "putself"                       then self_value
                  when "putstring", "putchilledstring" then IR::Literal.new(insn.operands.first?.try(&.as_s) || "")
                  when "duparray"                      then array_literal(insn)
                  when "newarray"                      then array_from_stack(insn, state)
                  when "opt_getconstant_path"          then constant_value(insn)
                  else                                      raise Unsupported.new("opcode #{insn.opcode} is not modelled")
                  end
          state.stack << Val.new(value, insn.opcode == "putself")
        end

        private def translate_stack_op(insn : Instruction, state : State) : Nil
          if insn.opcode == "dup"
            value = state.stack.last?
            raise Unsupported.new("dup reads an empty stack") unless value
            state.stack << value
          else
            raise Unsupported.new("pop reads an empty stack") if state.stack.empty?
            state.stack.pop
          end
        end

        private def push_local(insn : Instruction, state : State) : Nil
          name = local_name(insn)
          type = state.locals[name]?
          value = if type
                    IR::Var.new(name, type)
                  else
                    IR::Literal.new(nil)
                  end
          state.stack << Val.new(value)
        end

        private def assign_local(insn : Instruction, state : State, stmts : Array(IR::Expr)) : Nil
          value = state.stack.pop?
          raise Unsupported.new("#{insn.opcode} reads an empty stack") unless value
          name = local_name(insn)
          stmts << IR::Assign.new(name, value.expr)
          state.locals[name] = value.expr.static_type.normalize
        end

        private def local_name(insn : Instruction) : String
          operand = insn.operands.first?
          raise Unsupported.new("#{insn.opcode} without an operand") unless operand
          if slot = YARV.integer?(operand)
            index = @iseq.locals.size + 2 - slot.to_i
            return @iseq.locals[index] if index >= 0 && index < @iseq.locals.size
            return "slot_#{slot}"
          end
          name = YARV.symbol?(operand) || operand.as_s?
          raise Unsupported.new("#{insn.opcode} operand is not a local") unless name
          name.split('@').first
        end

        private def literal_operand(insn : Instruction) : IR::Expr
          return IR::Literal.new(0_i64) if insn.opcode == "putobject_INT2FIX_0_"
          return IR::Literal.new(1_i64) if insn.opcode == "putobject_INT2FIX_1_"
          operand = insn.operands.first?
          raise Unsupported.new("putobject without an operand") unless operand
          if symbol = YARV.symbol?(operand)
            return IR::Literal.new(IR::SymbolLiteral.new(symbol))
          end
          if value = YARV.integer?(operand)
            return IR::Literal.new(value)
          end
          if value = YARV.float?(operand)
            return IR::Literal.new(value)
          end
          if value = operand.as_s?
            return IR::Literal.new(value)
          end
          raise Unsupported.new("putobject operand is not modelled")
        end

        private def self_value : IR::Expr
          owner = @owner || "Object"
          IR::Literal.new(nil, IR::Type::Nominal.new(owner))
        end

        private def array_literal(insn : Instruction) : IR::Expr
          elements = insn.operands.first?.try(&.as_a?) || [] of JSON::Any
          type = array_type(elements.compact_map { |element| literal_type(element) })
          IR::Literal.new(nil, type)
        end

        private def array_from_stack(insn : Instruction, state : State) : IR::Expr
          count = insn.operands.first?.try { |operand| YARV.integer?(operand) } || 0
          values = count.positive? ? state.stack.pop(count.to_i) : [] of Val
          type = array_type(values.map(&.expr.static_type.normalize))
          IR::Literal.new(nil, type)
        end

        private def array_type(elements : Array(IR::Type)) : IR::Type
          return IR::Type::Nominal.new("Array") if elements.empty?
          IR::Type::Nominal.new("Array", [IR::Type::Union.new(elements).normalize])
        end

        private def literal_type(value : JSON::Any) : IR::Type?
          if YARV.symbol?(value)
            return IR::Type::SymbolTy.new
          end
          if YARV.integer?(value) || YARV.float?(value)
            return YARV.float?(value) ? IR::Type::FloatTy.new.as(IR::Type) : IR::Type::IntTy.new
          end
          value.as_s? ? IR::Type::StringTy.new.as(IR::Type) : nil
        end

        private def constant_value(insn : Instruction) : IR::Expr
          operand = insn.operands.first?
          parts = operand.try(&.as_a?) || [] of JSON::Any
          name = parts.compact_map { |part| YARV.symbol?(part) || part.as_s? }.join("::")
          raise Unsupported.new("constant path is not modelled") if name.empty?
          IR::ConstantRead.new(name, IR::Type::Nominal.new(name))
        end

        private def translate_call(insn : Instruction, state : State) : Nil
          calldata = insn.calldata
          raise Unsupported.new("#{insn.opcode} has no call metadata") unless calldata
          raise Unsupported.new("splat calls are not modelled") if calldata.splat?
          translate_call_with_args(insn, calldata, state)
        end

        private def translate_call_with_args(insn : Instruction, calldata : Calldata, state : State) : Nil
          argc = calldata.orig_argc
          if state.stack.size < argc + 1
            record_calldata_mismatch(insn, calldata, state, "calldata argc #{argc} exceeds the #{state.stack.size} values on the stack")
            state.stack << Val.new(IR::Literal.new(nil, IR::Type::Top.new))
            return
          end
          args = argc.positive? ? state.stack.pop(argc) : [] of Val
          receiver = state.stack.pop
          check_args_simple(insn, calldata, receiver, args)
          push_call(insn, calldata, receiver, args, argc, state)
        end

        private def push_call(
          insn : Instruction,
          calldata : Calldata,
          receiver : Val,
          args : Array(Val),
          argc : Int32,
          state : State,
        ) : Nil
          owner = receiver_owner(receiver)
          signature = @outer.signature_for(owner, calldata.mid, false)
          callee = "#{owner || "unknown"}##{calldata.mid}"
          if signature && arity_problem(argc, signature)
            record_arity_mismatch(insn, callee, calldata, receiver, args, signature)
          else
            record_site(insn, calldata, receiver, args, owner, signature)
          end
          result_type = signature.try(&.return_type) || fallback_type(calldata.mid, receiver, args)
          call = IR::Call.new(callee, args.map(&.expr), result_type).with_span(span_for(insn))
          state.stack << Val.new(call)
        end

        private def receiver_owner(receiver : Val) : String?
          return @owner if receiver.self_receiver
          owner_for(receiver.expr.static_type.normalize)
        end

        private def owner_for(type : IR::Type) : String?
          return type.name if type.is_a?(IR::Type::Nominal)
          return "Integer" if type.is_a?(IR::Type::IntTy)
          return "Float" if type.is_a?(IR::Type::FloatTy)
          return "String" if type.is_a?(IR::Type::StringTy)
          return "Symbol" if type.is_a?(IR::Type::SymbolTy)
          return "Bool" if type.is_a?(IR::Type::BoolTy)
          "Nil" if type.is_a?(IR::Type::NilTy)
        end

        private def record_site(
          insn : Instruction,
          calldata : Calldata,
          receiver : Val,
          args : Array(Val),
          owner : String?,
          signature : Contracts::Declarations::Signature?,
        ) : Nil
          _signature = signature
          argv = args.map(&.expr.static_type.normalize)
          @outer.add_call_site(
            @iseq,
            owner,
            false,
            receiver.self_receiver,
            receiver.self_receiver ? nil : receiver.expr.static_type.normalize,
            calldata.mid,
            argv,
            block_operand?(insn) || calldata.blockarg?,
            insn.line,
          )
        end

        private def block_operand?(insn : Instruction) : Bool
          insn.operands.any? { |operand| operand.as_h?.try(&.has_key?("iseq_id")) || false }
        end

        private def arity_problem(argc : Int32, signature : Contracts::Declarations::Signature) : Bool
          positional = signature.params.reject { |param| param.kind.keyword? || param.kind.keyword_rest? || param.kind.block? }
          required = positional.count(&.kind.required?)
          optional = positional.count(&.kind.optional?)
          rest = positional.any?(&.kind.rest?)
          argc < required || (!rest && argc > required + optional)
        end

        private def record_arity_mismatch(
          insn : Instruction,
          callee : String,
          calldata : Calldata,
          receiver : Val,
          args : Array(Val),
          signature : Contracts::Declarations::Signature,
        ) : Nil
          witness = witness_for(args.first?.try(&.expr) || receiver.expr)
          declared = signature.params.map(&.type.to_lean).join(", ")
          reason = "calldata argc #{calldata.orig_argc} does not match the declared arity of #{callee} (#{declared}); witness: #{witness}"
          arguments = [
            Callers::ArgumentResult.new(0, receiver.expr.static_type, IR::Type::Top.new, "refuted", reason),
          ]
          @outer.add_manual_site(@iseq, callee, reason, insn.line, arguments)
        end

        private def record_calldata_mismatch(insn : Instruction, calldata : Calldata, state : State, reason : String) : Nil
          witness = witness_for(state.stack.last?.try(&.expr) || IR::Literal.new(nil))
          callee = "#{calldata.mid}"
          arguments = [
            Callers::ArgumentResult.new(0, state.stack.last?.try(&.expr.static_type) || IR::Type::Top.new, IR::Type::Top.new, "refuted", reason),
          ]
          @outer.add_manual_site(@iseq, callee, "#{reason}; witness: #{witness}", insn.line, arguments)
        end

        private def witness_for(expr : IR::Expr) : String
          case type = expr.static_type.normalize
          when IR::Type::NilTy    then "nil"
          when IR::Type::BoolTy   then "true"
          when IR::Type::IntTy    then "0"
          when IR::Type::FloatTy  then "0.0"
          when IR::Type::StringTy then %("")
          when IR::Type::SymbolTy then ":example"
          when IR::Type::Nominal  then "#<#{type.name}>"
          else                         expr.static_type.to_lean
          end
        end

        private def check_args_simple(insn : Instruction, calldata : Calldata, receiver : Val, args : Array(Val)) : Nil
          return unless calldata.args_simple? && Translator::ARITHMETIC_MIDS.includes?(calldata.mid)
          receiver_type = receiver.expr.static_type.normalize
          argument_type = args.first?.try(&.expr.static_type.normalize)
          if receiver_type.is_a?(IR::Type::Nominal)
            assess_nominal_assumption(insn, receiver_type, calldata.mid)
          elsif receiver_type.is_a?(IR::Type::IntTy) && argument_type.is_a?(IR::Type::FloatTy)
            @outer.add_candidate(
              @iseq, "args_simple",
              "ARGS_SIMPLE assumes Fixnum arithmetic, but the argument is Float (Bignum or Float specialization)",
              insn.line,
            )
          end
        end

        # A user class breaks the ARGS_SIMPLE built-in operator assumption when
        # the declarations give the class its own operator; without that entry
        # the assumption stays unverified and is recorded as a cutoff.
        private def assess_nominal_assumption(insn : Instruction, receiver_type : IR::Type::Nominal, mid : String) : Nil
          if overrides_operator?(receiver_type, mid)
            @outer.add_candidate(
              @iseq, "args_simple",
              "ARGS_SIMPLE assumes built-in #{mid} on a number, but #{receiver_type.to_lean} declares its own #{mid}",
              insn.line,
            )
          else
            @outer.add_assumption_cutoff(
              @iseq,
              "ARGS_SIMPLE operator assumption on #{receiver_type.to_lean}##{mid} has no declaration",
              insn.line,
            )
          end
        end

        private def overrides_operator?(receiver_type : IR::Type::Nominal, mid : String) : Bool
          declarations = @outer.declarations
          return false unless declarations
          !declarations.lookup(receiver_type.name, mid, false).nil?
        end

        private def fallback_type(mid : String, receiver : Val, args : Array(Val)) : IR::Type
          return IR::Type::BoolTy.new if %w[< <= > >= == !=].includes?(mid)
          types = [receiver.expr.static_type.normalize] + args.map(&.expr.static_type.normalize)
          if mid == "length" || mid == "size"
            return IR::Type::IntTy.new
          end
          return IR::Type::IntTy.new if types.all?(IR::Type::IntTy)
          return IR::Type::FloatTy.new if types.any?(IR::Type::FloatTy)
          if mid == "+" && types.all?(IR::Type::StringTy)
            return IR::Type::StringTy.new
          end
          IR::Type::Top.new
        end

        private def span_for(insn : Instruction) : IR::SourceSpan
          line = insn.line < 1 ? 1 : insn.line
          IR::SourceSpan.new(@file, line, 1, line, 1)
        end
      end
    end
  end
end
