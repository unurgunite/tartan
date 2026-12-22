#!/usr/bin/env bash
# Check the claim statements and the axiom closure of every audited theorem.
#
# The Lean module `lean/Tartan/Tests/Claims.lean` restates each headline theorem
# as a named `Prop` and proves that claim by the theorem itself, so a changed
# statement breaks the build.  The same module runs `#audit_axioms`, which uses
# `Lean.collectAxioms` and allows only the three standard Lean axioms.
#
# This script also proves the checking machinery catches the two failures it
# exists to catch:
#   * a claim proved by a different theorem (statement mismatch)
#   * a theorem that depends on a custom axiom or `sorryAx`
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root/lean"

claims="Tartan/Tests/Claims.lean"
audited="$root/scripts/audited_theorems.txt"
self_test=0

usage() {
  cat <<'TEXT'
Usage: scripts/check_claims.sh [--self-test] [-h|--help]

  --self-test  also run two deliberately broken modules and require the build
               to reject them
TEXT
}

for argument in "$@"; do
  case "$argument" in
    --self-test) self_test=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "check_claims.sh: unknown option $argument" >&2; usage >&2; exit 2 ;;
  esac
done

if ! command -v lake >/dev/null 2>&1; then
  echo "check_claims.sh: lake is not on PATH; run scripts/bootstrap_lean.sh" >&2
  exit 2
fi

if [ ! -f "$claims" ]; then
  echo "check_claims.sh: missing $claims" >&2
  exit 2
fi

# Every theorem named in the audited list must be audited in the claims module.
# The `#audit_axioms` block is the source of truth for what the build checks, so
# a deleted name shows up here before it can silently leave the closure.
while IFS= read -r line; do
  case "$line" in
    ''|'#'*) continue ;;
  esac
  if ! grep -Fq "$line" "$claims"; then
    echo "check_claims.sh: $line is not audited in $claims" >&2
    exit 1
  fi
done < "$audited"

lake build TartanTests

if [ "$self_test" -eq 1 ]; then
  mismatch="Tartan/Tests/ClaimMismatchSelfTest.lean"
  custom="Tartan/Tests/ClaimAxiomSelfTest.lean"
  cleanup() {
    rm -f "$mismatch" "$custom"
    rm -rf .lake/build/lib/lean/Tartan/Tests/ClaimMismatchSelfTest.olean \
      .lake/build/lib/lean/Tartan/Tests/ClaimMismatchSelfTest.ilean \
      .lake/build/lib/lean/Tartan/Tests/ClaimAxiomSelfTest.olean \
      .lake/build/lib/lean/Tartan/Tests/ClaimAxiomSelfTest.ilean
  }
  trap cleanup EXIT
  cleanup

  # A claim proved by the wrong theorem must fail to elaborate.
  cat > "$mismatch" <<'LEAN'
import Tartan.Tests.Claims

theorem mutatedClaim : Tartan.Tests.Claims.lowerSpecClaim :=
  Tartan.IR.compiles_pure
LEAN
  if lake env lean "$mismatch" >/dev/null 2>&1; then
    echo "check_claims.sh: the statement self-test did not fail" >&2
    exit 1
  fi
  echo "check_claims.sh: statement self-test caught the mismatch"

  # A theorem that depends on a custom axiom must fail the zero-axiom audit.
  cat > "$custom" <<'LEAN'
import Tartan.Tests.Claims

axiom notAnAllowedAxiom : False

theorem dependsOnCustomAxiom : False := notAnAllowedAxiom

#audit_axioms dependsOnCustomAxiom
LEAN
  if lake env lean "$custom" >/dev/null 2>&1; then
    echo "check_claims.sh: the axiom self-test did not fail" >&2
    exit 1
  fi
  echo "check_claims.sh: axiom self-test caught the custom axiom"
fi

echo "check_claims.sh: claims and axiom closures match"
