#!/usr/bin/env bash
# Fail when the CI workflow or the documented local gate list loses a gate.
set -euo pipefail

root="${TARTAN_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$root"

ci_text="$(cat .github/workflows/ci.yml .github/actions/crystal-check/action.yml)"
readme_text="$(sed -n '/^## Development$/,/^## /p' README.md)"
missing=0

require_ci() {
  local name="$1" pattern="$2"
  if ! grep -Fq -- "$pattern" <<< "$ci_text"; then
    echo "check_ci_parity.sh: CI is missing the $name gate ($pattern)" >&2
    missing=1
  fi
}

require_readme() {
  local name="$1" pattern="$2"
  if ! grep -Fq -- "$pattern" <<< "$readme_text"; then
    echo "check_ci_parity.sh: README Development is missing the $name gate ($pattern)" >&2
    missing=1
  fi
}

require_both() {
  require_ci "$1" "$2"
  require_readme "$1" "$2"
}

require_both "formatting" "crystal tool format --check"
require_both "specs" "crystal spec"
require_both "ameba" "./bin/ameba"
require_both "catalyst" "./bin/catalyst --ci"
require_both "check_docs" "./scripts/check_docs.sh"
require_both "measure" "./scripts/measure.sh --check"
require_both "self coverage" "ruby scripts/check_self_coverage.rb"
require_both "script coverage" "ruby scripts/check_script_coverage.rb"
require_both "benchmark" "./scripts/benchmark.sh --check"
require_both "lint_c" "./scripts/lint_c.sh"
require_both "C tooling" "./scripts/c_tooling.sh"
require_both "C sanitizers" "./scripts/c_sanitizers.sh"
require_both "contract conformance" "ruby scripts/check_contracts.rb"
require_both "contract sources" "./scripts/check_contracts_source.sh"
require_both "corpus crystal" "./bin/tartan corpus corpus/crystal"
require_both "corpus ruby" "./bin/tartan corpus corpus/ruby"
require_both "generated files" "./scripts/check_generated.sh"
require_both "CI parity" "./scripts/check_ci_parity.sh"
# The round-trip check is being added separately; gate it as soon as its script exists.
if [[ -f "$root/scripts/check_round_trip.rb" ]]; then
  require_both "round trip" "ruby scripts/check_round_trip.rb"
fi
# Same for the source-level agreement check against the runtime.
if [[ -f "$root/scripts/check_agrees_source.rb" ]]; then
  require_both "agreement source" "ruby scripts/check_agrees_source.rb"
fi
# Same for the CRuby corpus comparison, which needs a built binary and Lean.
if [[ -f "$root/scripts/check_cruby_corpus.rb" ]]; then
  require_both "CRuby corpus" "ruby scripts/check_cruby_corpus.rb"
fi
if [[ -f "$root/scripts/check_cruby_model.rb" ]]; then
  require_both "CRuby model" "ruby scripts/check_cruby_model.rb"
fi
if [[ -f "$root/scripts/check_cruby_clamps.rb" ]]; then
  require_both "CRuby clamps" "ruby scripts/check_cruby_clamps.rb"
fi
if [[ -f "$root/scripts/check_corpus_fixtures.rb" ]]; then
  require_both "corpus fixtures" "ruby scripts/check_corpus_fixtures.rb"
fi
# Same for the pinned RBS/RBI conversion corpus.
if [[ -f "$root/scripts/check_rbs_corpus.rb" ]]; then
  require_both "RBS corpus" "ruby scripts/check_rbs_corpus.rb"
fi
# Same for the pinned CRuby instruction table and stack-effect check.
if [[ -f "$root/scripts/yarv_insns.rb" ]]; then
  require_both "YARV insns" "ruby scripts/yarv_insns.rb --check"
fi
if [[ -f "$root/scripts/yarv_dump.rb" ]]; then
  require_both "YARV dump" "ruby scripts/yarv_dump.rb --self-test"
  require_both "YARV audit" "./bin/tartan yarv-audit samples/ruby"
fi
if [[ -f "$root/scripts/check_premise_digests.rb" ]]; then
  require_both "premise digests" "ruby scripts/check_premise_digests.rb"
fi
if [[ -f "$root/scripts/check_gem_rbs.rb" ]]; then
  require_both "gem RBS conformance" "ruby scripts/check_gem_rbs.rb"
fi
if [[ -f "$root/scripts/check_conformance_fuzz.rb" ]]; then
  require_both "conformance fuzzer" "ruby scripts/check_conformance_fuzz.rb"
fi
if [[ -f "$root/scripts/check_sarif.rb" ]]; then
  require_both "SARIF report" "ruby scripts/check_sarif.rb"
fi
if [[ -f "$root/scripts/check_runtime_sweep.rb" ]]; then
  require_both "runtime sweep" "ruby scripts/check_runtime_sweep.rb"
fi
if [[ -f "$root/scripts/check_snapshot_pins.rb" ]]; then
  require_both "snapshot pins" "ruby scripts/check_snapshot_pins.rb"
fi
if [[ -f "$root/scripts/check_c_sanitizers.rb" ]]; then
  require_both "sanitizer drivers" "ruby scripts/check_c_sanitizers.rb"
fi
if [[ -f "$root/scripts/check_crystal_types.rb" ]]; then
  require_both "Crystal type differential" "ruby scripts/check_crystal_types.rb"
fi
if [[ -f "$root/scripts/check_core_drift.rb" ]]; then
  require_both "core drift" "ruby scripts/check_core_drift.rb"
fi
if [[ -f "$root/scripts/check_external_targets.rb" ]]; then
  require_readme "external targets" "ruby scripts/check_external_targets.rb"
fi
require_both "runtime observer" "./bin/tartan runtime --self-test"
if [[ -f "$root/scripts/yjit_fixtures.rb" ]]; then
  require_ci "YJIT fixtures" "ruby scripts/yjit_fixtures.rb"
  require_readme "YJIT fixtures" "ruby scripts/yjit_fixtures.rb"
fi
require_readme "Lean build" "lake build"
require_readme "Lean lint" "lake lint"
require_ci "Lean setup" ".github/actions/lean-setup"
require_readme "Lean setup" "scripts/install_lean.sh"
require_both "workflow pin" "ruby scripts/check_workflows.rb"
require_ci "Lean build" "build: true"
require_ci "Lean lint" "lint: true"
require_ci "Lean tests" "lake build TartanTests"
require_both "claim statements" "./scripts/check_claims.sh"
require_both "Lean test integrity" "./scripts/check_lean_tests.sh"
require_both "helper tools" "./scripts/install_helper_tools.sh"
require_both "helper lint" "./scripts/lint_helpers.sh"

if [[ "$missing" -ne 0 ]]; then
  exit 1
fi

echo "check_ci_parity.sh: CI, the composite action and README list every gate"
