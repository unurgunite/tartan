/-
  TARTAN — A small CRuby VALUE and heap object model.

  This is the vertical slice needed to state what `RB_TYPE_P` and `Check_Type`
  protect in CRuby C-routines. It models the immediate tags, the heap object
  families (`RObject`, `RArray`, `RString`) sharing an `RBasic` header, the
  shape identity, and the frozen bit.

  What is proved here is a model: type checks decide equality of the modelled
  tag, freezing and reshaping preserve the header invariants, and a live-set
  filter preserves the heap's shape table invariant. What is not proved here is
  the allocator, the mark/sweep implementation, the concrete bit layout of a
  `VALUE`, or the C representation of ivars and buffers. Those stay runtime
  hypotheses; in particular `HeapInvariant` is an assumption about a heap
  snapshot, not a theorem about CRuby's GC.

  `rb_len_t` is modelled as a wrapping 64-bit signed integer, which matches
  `long` on LP64 and `int64_t` on 64-bit mswin. On 32-bit builds `rb_len_t` is
  a 32-bit `long`; the fixed clamp is proved safe there too (`clamp32_bound`)
  and the pre-fix check still wraps (`clampLegacy32_unsafe`), but the `c-verify`
  obligations are emitted over `Int64`, so they assume a 64-bit `rb_len_t`.
  A buffer carries the invariant that an index is readable exactly below its
  length.
-/
import Tartan.Types
import Tartan.LowTypes
import Tartan.Refinement

namespace Tartan.CRuby

/-- The CRuby types that `RB_TYPE_P` and `Check_Type` can test. -/
inductive RubyType where
  | nil
  | false
  | true
  | fixnum
  | flonum
  | staticSymbol
  | object
  | array
  | string
  deriving DecidableEq, Repr

/-- The `RBasic` header shared by heap objects: class name, shape identity and
the frozen bit. The concrete layout is deliberately abstract. -/
structure RBasic where
  /-- The class of the object. -/
  klass : String
  /-- The shape identity assigned to the object's field layout. -/
  shapeId : Nat
  /-- Whether the object has been frozen. -/
  frozen : Bool
  deriving DecidableEq, Repr

/-- A plain heap object: `RBasic` plus a slot count. -/
structure RObject where
  /-- The shared header. -/
  basic : RBasic
  /-- The number of instance-variable slots. -/
  ivarCount : Nat
  deriving DecidableEq, Repr

/-- An `RArray`: `RBasic` plus its length and capacity. -/
structure RArray where
  /-- The shared header. -/
  basic : RBasic
  /-- The logical array length. -/
  length : Nat
  /-- The allocated capacity. -/
  capacity : Nat
  deriving DecidableEq, Repr

/-- An `RString`: `RBasic` plus its length and capacity. -/
structure RString where
  /-- The shared header. -/
  basic : RBasic
  /-- The logical byte length. -/
  length : Nat
  /-- The allocated capacity. -/
  capacity : Nat
  deriving DecidableEq, Repr

/-- A heap object family. -/
inductive HeapObject where
  | object (value : RObject)
  | array (value : RArray)
  | string (value : RString)
  deriving DecidableEq, Repr

/-- A modelled `VALUE`: immediates carry their tag, heap values carry the object
header. -/
inductive VALUE where
  | qNil
  | qFalse
  | qTrue
  | fixnum (n : Int)
  | flonum (bits : Nat)
  | staticSymbol (id : Nat)
  | heap (object : HeapObject)
  deriving DecidableEq, Repr


namespace RBasic

/-- Set the frozen bit on an `RBasic` header. -/
def freeze (b : RBasic) : RBasic :=
  { b with frozen := true }

/-- Replace the shape identity while keeping class and frozen bit. -/
def reshape (b : RBasic) (shapeId : Nat) : RBasic :=
  { b with shapeId := shapeId }

theorem freeze_klass (b : RBasic) : b.freeze.klass = b.klass := rfl

theorem freeze_shape (b : RBasic) : b.freeze.shapeId = b.shapeId := rfl

theorem freeze_frozen (b : RBasic) : b.freeze.frozen = true := rfl

theorem reshape_klass (b : RBasic) (shapeId : Nat) : (b.reshape shapeId).klass = b.klass := rfl

theorem reshape_frozen (b : RBasic) (shapeId : Nat) : (b.reshape shapeId).frozen = b.frozen := rfl

end RBasic

namespace HeapObject

/-- The `RBasic` header of a heap object. -/
def basic : HeapObject → RBasic
  | .object o => o.basic
  | .array a => a.basic
  | .string s => s.basic

/-- The class name stored in the object's header. -/
def klass (o : HeapObject) : String := o.basic.klass

/-- The shape identity stored in the object's header. -/
def shapeId (o : HeapObject) : Nat := o.basic.shapeId

/-- Freeze a heap object by setting the frozen bit in its header. -/
def freeze : HeapObject → HeapObject
  | .object o => .object { o with basic := o.basic.freeze }
  | .array a => .array { a with basic := a.basic.freeze }
  | .string s => .string { s with basic := s.basic.freeze }

/-- Change the shape identity of a heap object while preserving its family. -/
def reshape (o : HeapObject) (shapeId : Nat) : HeapObject :=
  match o with
  | .object x => .object { x with basic := x.basic.reshape shapeId }
  | .array x => .array { x with basic := x.basic.reshape shapeId }
  | .string x => .string { x with basic := x.basic.reshape shapeId }

theorem freeze_klass (o : HeapObject) : o.freeze.klass = o.klass := by
  cases o <;> rfl

theorem freeze_shape (o : HeapObject) : o.freeze.shapeId = o.shapeId := by
  cases o <;> rfl

theorem reshape_klass (o : HeapObject) (shapeId : Nat) :
    (o.reshape shapeId).klass = o.klass := by
  cases o <;> rfl

theorem reshape_shape (o : HeapObject) (shapeId : Nat) :
    (o.reshape shapeId).shapeId = shapeId := by
  cases o <;> rfl

end HeapObject

namespace VALUE

/-- The tag observed by `RB_TYPE_P`. -/
def valueType : VALUE → RubyType
  | .qNil => .nil
  | .qFalse => .false
  | .qTrue => .true
  | .fixnum _ => .fixnum
  | .flonum _ => .flonum
  | .staticSymbol _ => .staticSymbol
  | .heap (.object _) => .object
  | .heap (.array _) => .array
  | .heap (.string _) => .string

/-- The class name of a heap value, if the value is on the heap. -/
def heapKlass? : VALUE → Option String
  | .heap o => some o.klass
  | _ => none

/-- `RB_TYPE_P` as a boolean test of the modelled tag. -/
def rbTypeP (v : VALUE) (expected : RubyType) : Bool :=
  decide (v.valueType = expected)

/-- `Check_Type`: return the value when the tag matches, otherwise report the
type error by returning `none`. -/
def checkType (v : VALUE) (expected : RubyType) : Option VALUE :=
  if v.valueType = expected then some v else none

/-- The length of an `RArray`, available only after its tag was checked. -/
def rarrayLen? : VALUE → Option Nat
  | .heap (.array a) => some a.length
  | _ => none

/-- The length of an `RString`, available only after its tag was checked. -/
def rstringLen? : VALUE → Option Nat
  | .heap (.string s) => some s.length
  | _ => none

/-- Freezing a heap value sets the frozen bit; immediates are unchanged. -/
def freeze : VALUE → VALUE
  | .heap o => .heap o.freeze
  | v => v

/-- Re-shaping a heap value changes only its shape identity. -/
def reshape (v : VALUE) (shapeId : Nat) : VALUE :=
  match v with
  | .heap o => .heap (o.reshape shapeId)
  | v => v

/-- The low-level algebra view of a value, used to connect the model to
`Tartan.Refines`. -/
def toLowTy : VALUE → LowTy
  | .qNil => .qNil
  | .qFalse => .qFalse
  | .qTrue => .qTrue
  | .fixnum _ => .fixnum
  | .flonum _ => .flonum
  | .staticSymbol _ => .staticSymbol
  | .heap o => .heapShape o.klass o.shapeId

theorem rbTypeP_eq_true {v : VALUE} {expected : RubyType} :
    v.rbTypeP expected = true ↔ v.valueType = expected := by
  simp [rbTypeP]

theorem checkType_some {v : VALUE} {expected : RubyType} :
    v.checkType expected = some v ↔ v.valueType = expected := by
  unfold checkType
  split <;> simp_all

theorem rarrayLen?_some_type {v : VALUE} {n : Nat} (h : v.rarrayLen? = some n) :
    v.valueType = .array := by
  cases v with
  | heap o =>
      cases o <;> simp [rarrayLen?, valueType] at h ⊢
  | _ => simp [rarrayLen?] at h

theorem rstringLen?_some_type {v : VALUE} {n : Nat} (h : v.rstringLen? = some n) :
    v.valueType = .string := by
  cases v with
  | heap o =>
      cases o <;> simp [rstringLen?, valueType] at h ⊢
  | _ => simp [rstringLen?] at h

theorem freeze_type (v : VALUE) : v.freeze.valueType = v.valueType := by
  cases v with
  | heap o => cases o <;> rfl
  | _ => rfl

theorem freeze_idempotent (v : VALUE) : v.freeze.freeze = v.freeze := by
  cases v with
  | heap o =>
      cases o with
      | object x => simp [freeze, HeapObject.freeze, RBasic.freeze]
      | array x => simp [freeze, HeapObject.freeze, RBasic.freeze]
      | string x => simp [freeze, HeapObject.freeze, RBasic.freeze]
  | _ => rfl

theorem reshape_type (v : VALUE) (shapeId : Nat) :
    (v.reshape shapeId).valueType = v.valueType := by
  cases v with
  | heap o => cases o <;> rfl
  | _ => rfl

theorem reshape_klass (v : VALUE) (shapeId : Nat) :
    (v.reshape shapeId).heapKlass? = v.heapKlass? := by
  cases v with
  | heap o => cases o <;> rfl
  | _ => rfl

end VALUE

/-! ### Machine lengths

`rb_len_t` is a signed 64-bit integer on the supported platforms, so a sum of
two lengths can wrap. The clamps below are the shapes array code uses after a
slice position was fixed up: the pre-fix check adds `pos` and `len` before
comparing, the fixed check subtracts the already-bounded `pos` from `orig`.
-/

namespace Length

/-- `RB_LEN_MAX` on a platform where `rb_len_t` is a signed 64-bit integer. -/
def rbLenMax : Int64 := Int64.maxValue

/-- Clamp `len` to the remaining length `orig - pos`, without adding. -/
def clamp (orig pos len : Int64) : Int64 :=
  if len > orig - pos then orig - pos else len

/-- The pre-fix clamp: the check adds `pos` and `len` before comparing. -/
def clampLegacy (orig pos len : Int64) : Int64 :=
  if orig < pos + len then orig - pos else len

theorem clamp_bound (orig pos len : Int64) : clamp orig pos len ≤ orig - pos := by
  unfold clamp
  split
  · exact Int64.le_refl _
  · rename_i hlt
    rw [Int64.le_iff_toInt_le]
    have hlt' : ¬ Int64.toInt (orig - pos) < Int64.toInt len := by
      simpa [Int64.lt_iff_toInt_lt] using hlt
    omega

theorem clamp_nonneg (orig pos len : Int64) (hpos : 0 ≤ pos) (hle : pos ≤ orig)
    (hlen : 0 ≤ len) : 0 ≤ clamp orig pos len := by
  unfold clamp
  split
  · rw [Int64.le_iff_toInt_le, Int64.toInt_zero, Int64.toInt_sub_of_le orig pos hpos hle]
    have hle' : Int64.toInt pos ≤ Int64.toInt orig := Int64.le_iff_toInt_le.mp hle
    have hpos' : 0 ≤ Int64.toInt pos := by simpa using Int64.le_iff_toInt_le.mp hpos
    omega
  · exact hlen

/-- The pre-fix check lets a wrapped sum through: with `orig_len = 1` and
`pos = 1`, `pos + len` wraps negative and the clamp is skipped. -/
theorem clampLegacy_wraps : clampLegacy 1 1 rbLenMax = rbLenMax := by decide

theorem clampLegacy_unsafe : ∃ orig pos len : Int64, clampLegacy orig pos len > orig - pos :=
  ⟨1, 1, rbLenMax, by decide⟩

/-- A CRuby platform family, named by the width of `rb_len_t`. -/
inductive Platform where
  /-- 64-bit Unix: `long` is 64-bit, so `rb_len_t` is 64-bit. -/
  | lp64
  /-- 64-bit Windows: `long` is 32-bit, so `rb_len_t` is `int64_t`. -/
  | llp64
  /-- 32-bit: `long` is 32-bit, so `rb_len_t` is 32-bit. -/
  | ilp32
  deriving DecidableEq, Repr

/-- `RB_LEN_MAX` on a 32-bit `rb_len_t` platform (`ILP32`). -/
def rbLenMax32 : Int32 := Int32.maxValue

/-- The fixed clamp at 32-bit width: subtract the already-bounded `pos`. -/
def clamp32 (orig pos len : Int32) : Int32 :=
  if len > orig - pos then orig - pos else len

/-- The pre-fix clamp at 32-bit width: add `pos` and `len` before comparing. -/
def clampLegacy32 (orig pos len : Int32) : Int32 :=
  if orig < pos + len then orig - pos else len

theorem clamp32_bound (orig pos len : Int32) : clamp32 orig pos len ≤ orig - pos := by
  unfold clamp32
  split
  · exact Int32.le_refl _
  · rename_i hlt
    rw [Int32.le_iff_toInt_le]
    have hlt' : ¬ Int32.toInt (orig - pos) < Int32.toInt len := by
      simpa [Int32.lt_iff_toInt_lt] using hlt
    omega

theorem clamp32_nonneg (orig pos len : Int32) (hpos : 0 ≤ pos) (hle : pos ≤ orig)
    (hlen : 0 ≤ len) : 0 ≤ clamp32 orig pos len := by
  unfold clamp32
  split
  · rw [Int32.le_iff_toInt_le, Int32.toInt_zero, Int32.toInt_sub_of_le orig pos hpos hle]
    have hle' : Int32.toInt pos ≤ Int32.toInt orig := Int32.le_iff_toInt_le.mp hle
    have hpos' : 0 ≤ Int32.toInt pos := by simpa using Int32.le_iff_toInt_le.mp hpos
    omega
  · exact hlen

theorem clampLegacy32_wraps : clampLegacy32 1 1 rbLenMax32 = rbLenMax32 := by decide

/-- The pre-fix check wraps at 32-bit width too: `1 + Int32.maxValue` wraps
negative, so the clamp is skipped. -/
theorem clampLegacy32_unsafe :
    ∃ orig pos len : Int32, clampLegacy32 orig pos len > orig - pos :=
  ⟨1, 1, rbLenMax32, by decide⟩

end Length

/-- A modelled element buffer: the logical length and the lookup that answers an
in-range index. -/
structure Buffer where
  /-- The logical length, the modelled result of `RARRAY_LEN`. -/
  length : Nat
  /-- Element lookup, the modelled `RARRAY_AREF` as an option. -/
  get? : Nat → Option VALUE

/-- The invariant of a live buffer: an index is readable exactly when it lies
below the logical length. -/
structure BufferInvariant (b : Buffer) : Prop where
  get?_some_iff : ∀ i : Nat, (b.get? i).isSome ↔ i < b.length

namespace Bounds

/-- Reading an element at an index, the modelled `RARRAY_AREF`. -/
def aref? (b : Buffer) (i : Nat) : Option VALUE := b.get? i

theorem aref?_some_of_lt (b : Buffer) (hinv : BufferInvariant b) {i : Nat}
    (h : i < b.length) : (aref? b i).isSome := (hinv.get?_some_iff i).mpr h

theorem aref?_none_of_ge (b : Buffer) (hinv : BufferInvariant b) {i : Nat}
    (h : ¬ i < b.length) : aref? b i = none := by
  cases hget : b.get? i with
  | none => simp [aref?, hget]
  | some v => exact absurd ((hinv.get?_some_iff i).mp (by simp [hget])) h

theorem aref?_some_length (b : Buffer) (hinv : BufferInvariant b) {i : Nat}
    {v : VALUE} (h : aref? b i = some v) : i < b.length := by
  have hsome : (b.get? i).isSome := by
    simp [aref?] at h
    simp [h]
  exact (hinv.get?_some_iff i).mp hsome

end Bounds

/-- A snapshot of live heap objects and the shape table that justifies their
`(shapeId, class)` pairs. -/
structure Heap where
  /-- Shape table entries pairing a shape identity with its class. -/
  shapes : List (Nat × String)
  /-- The live heap objects in the snapshot. -/
  objects : List HeapObject
  deriving Repr

/-- The runtime hypothesis about a heap snapshot: every live object's shape and
class are present in the shape table. -/
structure HeapInvariant (h : Heap) : Prop where
  shape_known : ∀ obj : HeapObject, obj ∈ h.objects → (obj.shapeId, obj.klass) ∈ h.shapes

namespace Heap

/-- Keep only the objects selected by a predicate, as a collection step would. -/
def liveSubset (h : Heap) (keep : HeapObject → Bool) : Heap :=
  { h with objects := h.objects.filter keep }

/-- Freeze every live heap object in a snapshot. -/
def freeze (h : Heap) : Heap :=
  { h with objects := h.objects.map HeapObject.freeze }

theorem liveSubset_preserves_invariant (h : Heap) (keep : HeapObject → Bool)
    (hinv : HeapInvariant h) : HeapInvariant (liveSubset h keep) := by
  constructor
  intro obj hmem
  exact hinv.shape_known obj (List.mem_filter.mp hmem).1

theorem freeze_preserves_invariant (h : Heap) (hinv : HeapInvariant h) :
    HeapInvariant (freeze h) := by
  constructor
  intro obj hmem
  rcases List.mem_map.mp hmem with ⟨original, horig, rfl⟩
  have hknown := hinv.shape_known original horig
  simpa [freeze, HeapObject.freeze_shape, HeapObject.freeze_klass] using hknown

end Heap

/-! ### Relation to the layered algebra -/

/-- A heap value refines the nominal contract of its class. -/
theorem heap_refines_nominal (o : HeapObject) :
    Refines (VALUE.heap o).toLowTy (.nominal o.klass []) :=
  Refines.heap_shape o.klass o.shapeId

/-- The immediate tags refine their source contracts. -/
theorem nil_refines : Refines VALUE.qNil.toLowTy .nilTy := .nil

theorem false_refines : Refines VALUE.qFalse.toLowTy .boolTy := .bool_false

theorem true_refines : Refines VALUE.qTrue.toLowTy .boolTy := .bool_true

theorem fixnum_refines (n : Int) : Refines (VALUE.fixnum n).toLowTy .intTy := .fixnum_int

theorem flonum_refines (bits : Nat) : Refines (VALUE.flonum bits).toLowTy .floatTy := .flonum_float

theorem symbol_refines (id : Nat) : Refines (VALUE.staticSymbol id).toLowTy .symbolTy := .symbol

/-! ### Primitive contracts

A narrow executable semantics for three entries of `contracts/ruby/core.json`
(`Int#+`, `Int#<`, `String#size`). Each operation returns an `Outcome`: a
returned `VALUE`, a promoted `bignum` (an integer outside the immediate range),
or a raised exception named by class. The theorems say what the contract
promises when the tags are right, and what happens when they are not.

The model is not all of Ruby: fixnum immediates are a 63-bit signed range, a
bignum is only a distinct outcome with no value attached, coercion and
`method_missing` are absent, and strings are modelled only by their byte length.
-/

namespace Primitives

open VALUE

/-- The smallest 64-bit fixnum immediate, `-2^62`. -/
def fixnumMin : Int := -(2 ^ 62)

/-- The largest 64-bit fixnum immediate, `2^62 - 1`. -/
def fixnumMax : Int := 2 ^ 62 - 1

/-- Whether an integer fits in a fixnum immediate on a 64-bit build. -/
def inFixnumRange (n : Int) : Bool := decide (fixnumMin ≤ n ∧ n ≤ fixnumMax)

/-- The well-formedness invariant for modelled values: a fixnum immediate lies
in the 63-bit immediate range, and a string's byte length fits a fixnum. -/
def WellFormed : VALUE → Prop
  | .fixnum n => inFixnumRange n = true
  | .heap (.string s) => s.length ≤ fixnumMax.toNat
  | _ => True

/-- The result of a modelled primitive operation. -/
inductive Outcome where
  | value (v : VALUE)
  | bignum
  | raise (kind : String)
  deriving DecidableEq, Repr

/-- `Integer#+(other)`: adding two fixnums that fit an immediate returns a
fixnum, leaving the range promotes to a bignum, and a non-Integer operand
raises `TypeError`. -/
def intAdd (a b : VALUE) : Outcome :=
  match a, b with
  | .fixnum n, .fixnum m =>
      if inFixnumRange (n + m) then .value (.fixnum (n + m)) else .bignum
  | _, _ => .raise "TypeError"

/-- `Integer#<(other)`: comparing two fixnums answers a boolean, and a
non-Integer operand raises `TypeError`. -/
def intLt (a b : VALUE) : Outcome :=
  match a, b with
  | .fixnum n, .fixnum m => .value (if n < m then .qTrue else .qFalse)
  | _, _ => .raise "TypeError"

/-- `String#size`: the byte length as a fixnum. -/
def stringSize (v : VALUE) : Outcome :=
  match v with
  | .heap (.string s) => .value (.fixnum (Int.ofNat s.length))
  | _ => .raise "NoMethodError"

theorem eq_fixnum_of_valueType {v : VALUE} (h : v.valueType = .fixnum) :
    ∃ n, v = .fixnum n := by
  cases v with
  | fixnum n => exact ⟨n, rfl⟩
  | heap o => cases o <;> simp [VALUE.valueType] at h
  | _ => simp [VALUE.valueType] at h

theorem eq_string_of_valueType {v : VALUE} (h : v.valueType = .string) :
    ∃ s : RString, v = .heap (.string s) := by
  cases v with
  | heap o =>
      cases o with
      | string s => exact ⟨s, rfl⟩
      | _ => simp [VALUE.valueType] at h
  | _ => simp [VALUE.valueType] at h

/-- Boundary checks for the fixnum immediate range: both endpoints are in
range, one past either endpoint is not, and zero is in range. -/
theorem fixnum_range_bounds :
    inFixnumRange fixnumMin = true ∧ inFixnumRange fixnumMax = true ∧
      inFixnumRange (fixnumMax + 1) = false ∧ inFixnumRange (fixnumMin - 1) = false ∧
      inFixnumRange 0 = true := by decide

theorem int_add_in_range (n m : Int) (h : inFixnumRange (n + m) = true) :
    intAdd (.fixnum n) (.fixnum m) = .value (.fixnum (n + m)) := by
  simp [intAdd, h]

theorem int_add_overflow (n m : Int) (h : inFixnumRange (n + m) = false) :
    intAdd (.fixnum n) (.fixnum m) = .bignum := by
  simp [intAdd, h]

/-- The `Int#+` contract: two fixnums either return a fixnum that refines `Int`
or promote to a bignum. -/
theorem int_add_contract (a b : VALUE) (ha : a.valueType = .fixnum)
    (hb : b.valueType = .fixnum) :
    (∃ v, intAdd a b = .value v ∧ v.valueType = .fixnum ∧ Refines v.toLowTy .intTy) ∨
      intAdd a b = .bignum := by
  rcases eq_fixnum_of_valueType ha with ⟨n, rfl⟩
  rcases eq_fixnum_of_valueType hb with ⟨m, rfl⟩
  simp only [intAdd]
  split
  · left
    exact ⟨.fixnum (n + m), rfl, rfl, .fixnum_int⟩
  · right; rfl

/-- The `Int#<` contract: two fixnums return `true` or `false`, which refines
`Bool`, and `true` exactly when the left operand is smaller. -/
theorem int_lt_contract (a b : VALUE) (ha : a.valueType = .fixnum)
    (hb : b.valueType = .fixnum) :
    ∃ n m, a = .fixnum n ∧ b = .fixnum m ∧
      (intLt a b = .value .qTrue ↔ n < m) ∧
      (intLt a b = .value .qFalse ↔ ¬ n < m) ∧
      ∃ v, intLt a b = .value v ∧ Refines v.toLowTy .boolTy := by
  rcases eq_fixnum_of_valueType ha with ⟨n, rfl⟩
  rcases eq_fixnum_of_valueType hb with ⟨m, rfl⟩
  refine ⟨n, m, rfl, rfl, ?_, ?_, ?_⟩
  · simp [intLt]
  · simp [intLt]
  · by_cases h : n < m <;> simp [intLt, h, true_refines, false_refines]

/-- The `String#size` contract: a string returns a fixnum equal to its byte
length and refining `Int`. -/
theorem string_size_contract (v : VALUE) (hv : v.valueType = .string) :
    ∃ s : RString, v = .heap (.string s) ∧
      stringSize v = .value (.fixnum (Int.ofNat s.length)) ∧
      ∃ r, stringSize v = .value r ∧ r.valueType = .fixnum ∧ Refines r.toLowTy .intTy := by
  rcases eq_string_of_valueType hv with ⟨s, rfl⟩
  exact ⟨s, rfl, rfl, ⟨.fixnum (Int.ofNat s.length), rfl, rfl, .fixnum_int⟩⟩

/-- A witness to the documented overflow outcome: `max fixnum + 1` promotes. -/
theorem int_add_overflow_witness :
    intAdd (.fixnum fixnumMax) (.fixnum 1) = .bignum := by
  apply int_add_overflow
  decide

/-- `Integer#+` always yields a well-formed fixnum, a bignum or a raise, and a
returned fixnum is in the immediate range. -/
theorem int_add_wellFormed (a b : VALUE) :
    (∃ v, intAdd a b = .value v ∧ WellFormed v) ∨
      intAdd a b = .bignum ∨ ∃ kind, intAdd a b = .raise kind := by
  cases a with
  | fixnum n =>
    cases b with
    | fixnum m =>
      simp only [intAdd]
      split
      · rename_i h
        left
        exact ⟨.fixnum (n + m), rfl, h⟩
      · right; left; rfl
    | _ => right; right; exact ⟨"TypeError", rfl⟩
  | _ =>
    cases b <;> simp [intAdd]

/-- `String#size` preserves well-formedness: a string whose byte length fits a
fixnum returns a fixnum in the immediate range. -/
theorem string_size_wellFormed (v : VALUE) (hv : WellFormed v)
    (hs : v.valueType = .string) :
    ∃ r, stringSize v = .value r ∧ WellFormed r := by
  rcases eq_string_of_valueType hs with ⟨s, rfl⟩
  have hlen : s.length ≤ fixnumMax.toNat := hv
  refine ⟨.fixnum (Int.ofNat s.length), rfl, ?_⟩
  unfold WellFormed inFixnumRange
  have hmin : fixnumMin = -4611686018427387904 := by decide
  have hmax' : fixnumMax = 4611686018427387903 := by decide
  simp only [hmin, hmax', decide_eq_true_eq]
  have hnat : Int.ofNat s.length = (s.length : Int) := rfl
  omega

end Primitives

end Tartan.CRuby
