import Lake
open Lake DSL

require "leanprover-community" / "batteries" @ git "v4.36.0"

package Tartan where
  leanOptions := #[
    ⟨`autoImplicit, false⟩
  ]
  lintDriver := "batteries/runLinter"
  lintDriverArgs := #["Tartan"]

@[default_target]
lean_lib Tartan where
  roots := #[`Tartan]

@[default_target]
lean_lib TartanTests where
  roots := #[`TartanTests]
