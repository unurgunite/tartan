/-
  TARTAN — Call typings as explicit premises.

  Some obligations cannot be proved from the sources alone: an external gem
  contract, a method the frontend could not resolve, a metaprogrammed method.
  Turning those into a silent `Tartan.Ty.top` loses information, and adding a
  custom `axiom` breaks the kernel promise.  The third option is a `Prop`
  parameter of the generated theorem: the certificate then carries the premise
  in the open instead of hiding it in the trusted base.

  `CallTyping symbol ty` reads "the call with this symbol returns a value of
  type `ty`".  `ConstantValue name ty` reads "the constant `name` holds a value
  of type `ty` for the whole run".  Neither has constructors on purpose: a
  premise can only be discharged by evidence outside this module — a
  certificate for the callee, or a runtime assertion — so nothing can fabricate
  one inside a proof.
-/
import Tartan.Types

namespace Tartan

/-- The call with `symbol` returns a value of type `ty`. -/
inductive CallTyping : String → Ty → Prop

/-- The constant `name` holds a value of type `ty` for the whole run. -/
inductive ConstantValue : String → Ty → Prop

end Tartan
