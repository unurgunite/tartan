/-
  TARTAN — Call typings as explicit premises.

  Some obligations cannot be proved from the sources alone: an external gem
  contract, a method the frontend could not resolve, a metaprogrammed method.
  Turning those into a silent `Tartan.Ty.top` loses information, and adding a
  custom `axiom` breaks the kernel promise.  The third option is a `Prop`
  parameter of the generated theorem: the certificate then carries the premise
  in the open instead of hiding it in the trusted base.

  `CallTyping symbol ty` reads "the call with this symbol returns a value of
  type `ty`".  It has no constructors on purpose: a premise can only be
  discharged by a certificate for the callee, which lives outside this module,
  so nothing can fabricate one inside a proof.
-/
import Tartan.Types

namespace Tartan

/-- The call with `symbol` returns a value of type `ty`. -/
inductive CallTyping : String → Ty → Prop

end Tartan
