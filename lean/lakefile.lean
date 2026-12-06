import Lake
open Lake DSL

require "leanprover-community" / "batteries" @ git "v4.36.0"

package tartan where
  leanOptions := #[
    ⟨`autoImplicit, false⟩
  ]
  lintDriver := "batteries/runLinter"
  lintDriverArgs := #["Tartan"]

@[default_target]
lean_lib Tartan where
  roots := #[`Tartan]
