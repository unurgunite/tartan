require "../../frontends/cruby_c/clamp"

module Tartan
  module Backends
    module Lean4
      # Emits the Lean obligation for a recognised C clamp: a definition of the
      # clamped value over the platform width (`Int64` for LP64/LLP64, `Int32`
      # for ILP32), and the bound the clamp promises.  The witness module states
      # the negation of that bound at one input, so Lean checks a refutation
      # instead of a failed proof search.
      module CrubyEmitter
        extend self

        # `rb_len_t` width of the platform the C code is compiled for: CRuby
        # defines it as `long`, 64-bit on LP64/64-bit mswin and 32-bit on ILP32.
        enum Width
          W64
          W32

          def type_name : String
            self == W64 ? "Int64" : "Int32"
          end

          def self.parse(token : String) : Width?
            case token
            when "lp64", "llp64", "w64", "64" then W64
            when "ilp32", "w32", "32"         then W32
            end
          end
        end

        struct Witness
          getter orig : Int64
          getter pos : Int64
          getter len : Int64

          def initialize(@orig : Int64, @pos : Int64, @len : Int64)
          end

          def ==(other : Witness) : Bool
            @orig == other.orig && @pos == other.pos && @len == other.len
          end
        end

        # The module for one clamp, with the proof script for `len ≤ orig - pos`.
        def emit(clamp : Frontends::CrubyC::Clamp, width : Width = Width::W64) : String
          type = width.type_name
          name = definition_name(clamp)
          String.build do |io|
            io.puts preamble
            io.puts "/-- `#{clamp.function}`: a clamp of `#{clamp.len}` to the remaining length. -/"
            io.puts "def #{name} (#{binder(clamp, type)}) : #{type} :="
            io.puts "  if #{clamp.condition} then #{clamp.stored} else #{clamp.len}"
            io.puts ""
            io.puts "theorem #{name}_bound (#{binder(clamp, type)}) :"
            io.puts "    #{name} #{clamp.orig} #{clamp.pos} #{clamp.len} ≤ #{clamp.orig} - #{clamp.pos} := by"
            io.puts "  unfold #{name}"
            io.puts "  split"
            io.puts "  · exact #{type}.le_refl _"
            io.puts "  · rename_i h"
            io.puts "    rw [#{type}.le_iff_toInt_le]"
            io.puts "    simp only [#{type}.lt_iff_toInt_lt] at h"
            io.puts "    omega"
            io.puts ""
            io.puts "end Tartan.CRuby.Obligations"
          end
        end

        # The module that refutes one clamp at a concrete input: the definition
        # stays, the bound is replaced by its negation at the witness.
        def emit_witness(clamp : Frontends::CrubyC::Clamp, witness : Witness, width : Width = Width::W64) : String
          type = width.type_name
          name = definition_name(clamp)
          String.build do |io|
            io.puts preamble
            io.puts "/-- `#{clamp.function}`: counterexample to the clamp bound. -/"
            io.puts "def #{name} (#{binder(clamp, type)}) : #{type} :="
            io.puts "  if #{clamp.condition} then #{clamp.stored} else #{clamp.len}"
            io.puts ""
            io.puts "theorem #{name}_witness :"
            io.puts "    ¬ (#{name} #{literal(witness.orig, width)} #{literal(witness.pos, width)} " \
                    "#{literal(witness.len, width)} " \
                    "≤ #{literal(witness.orig, width)} - #{literal(witness.pos, width)}) := by"
            io.puts "  decide"
            io.puts ""
            io.puts "end Tartan.CRuby.Obligations"
          end
        end

        # The module for a guarded element access: the obligation is that the
        # index is below the buffer length, under the hypotheses the rejecting
        # condition established (`0 ≤ index`, `length ≤ index` is excluded).
        def emit_bounds(access : Frontends::CrubyC::BoundsAccess) : String
          name = bounds_name(access)
          String.build do |io|
            io.puts preamble
            io.puts "/-- `#{access.function}`: element index bound. -/"
            io.puts "theorem #{name} (len #{access.index} : Int64)"
            io.puts "    (hge : (0 : Int64) ≤ #{access.index}) (hlen : #{access.index} < len) :"
            io.puts "    (Int64.toInt #{access.index}).toNat < (Int64.toInt len).toNat := by"
            io.puts "  have hge' : 0 ≤ Int64.toInt #{access.index} := Int64.le_iff_toInt_le.mp hge"
            io.puts "  have hlt' : Int64.toInt #{access.index} < Int64.toInt len := Int64.lt_iff_toInt_lt.mp hlen"
            io.puts "  omega"
            io.puts ""
            io.puts "end Tartan.CRuby.Obligations"
          end
        end

        # The module that refutes an unguarded access: the negation of the
        # bound at one concrete index and length, checked by `decide`.
        def emit_bounds_witness(access : Frontends::CrubyC::BoundsAccess, index : Int64, length : Int64) : String
          name = bounds_name(access)
          String.build do |io|
            io.puts preamble
            io.puts "/-- `#{access.function}`: counterexample to the element index bound. -/"
            io.puts "theorem #{name}_witness :"
            io.puts "    ¬ ((Int64.toInt #{literal(index, Width::W64)}).toNat < (Int64.toInt #{literal(length, Width::W64)}).toNat) := by"
            io.puts "  decide"
            io.puts ""
            io.puts "end Tartan.CRuby.Obligations"
          end
        end

        def bounds_name(access : Frontends::CrubyC::BoundsAccess) : String
          cleaned = access.function.chars.map { |char| char.alphanumeric? || char.in?('_', '?', '!') ? char : '_' }.join
          "bounds_#{cleaned}"
        end

        # `orig_len`, `pos` and `len` as the clamp named them.
        private def binder(clamp : Frontends::CrubyC::Clamp, type : String) : String
          "#{clamp.orig} #{clamp.pos} #{clamp.len} : #{type}"
        end

        private def literal(value : Int64, width : Width) : String
          max = width == Width::W64 ? Int64::MAX : Int32::MAX.to_i64
          min = width == Width::W64 ? Int64::MIN : Int32::MIN.to_i64
          type = width.type_name
          if value == max
            "#{type}.maxValue"
          elsif value == min
            "#{type}.minValue"
          elsif value < 0
            "(#{value} : #{type})"
          else
            "(#{value} : #{type})"
          end
        end

        private def preamble : String
          String.build do |io|
            io.puts "import Tartan.CRuby"
            io.puts ""
            io.puts "namespace Tartan.CRuby.Obligations"
            io.puts ""
          end
        end

        # A C function name is a Lean identifier once the characters Lean does
        # not take are replaced, so a static symbol keeps a readable name.
        def definition_name(clamp : Frontends::CrubyC::Clamp) : String
          cleaned = clamp.function.chars.map { |char| char.alphanumeric? || char.in?('_', '?', '!') ? char : '_' }.join
          "clamp_#{cleaned}"
        end
      end
    end
  end
end
