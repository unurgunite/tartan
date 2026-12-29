#!/usr/bin/env bash
# Check that every Lean test module is imported and compiled, that Lean warnings
# are errors, and that every audited theorem name still exists.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
self_test=0

usage() {
  cat <<'TEXT'
Usage: scripts/check_lean_tests.sh [--self-test] [-h|--help]

  --self-test  also verify that a missing import and a renamed audited theorem
               are rejected
TEXT
}

for argument in "$@"; do
  case "$argument" in
    --self-test) self_test=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "check_lean_tests.sh: unknown option $argument" >&2; usage >&2; exit 2 ;;
  esac
done

check_imports() {
  local base="$1" tests="$1/lean/Tartan/Tests" index="$1/lean/Tartan/Tests.lean"
  local file name
  for file in "$tests"/*.lean; do
    name="$(basename "$file" .lean)"
    if ! grep -Fqx "import Tartan.Tests.$name" "$index"; then
      echo "check_lean_tests.sh: Tartan/Tests/$name.lean is not imported from Tartan/Tests.lean" >&2
      return 1
    fi
  done
}

check_theorems() {
  local base="$1" audited="$1/scripts/audited_theorems.txt" name escaped
  while IFS= read -r name; do
    case "$name" in ''|'#'*) continue ;; esac
    # Escape the name so a theorem called `aref?_some_of_lt` is matched literally
    # instead of `?` acting as an ERE quantifier.
    escaped="$(printf '%s' "$name" | sed 's/[][\\.^$*+?(){}|]/\\&/g')"
    if ! grep -REq "^[[:space:]]*theorem[[:space:]]+$escaped([[:space:]]|$)" "$base/lean" --include='*.lean'; then
      echo "check_lean_tests.sh: audited theorem $name is missing from lean/" >&2
      return 1
    fi
  done < "$audited"
}

check_structure() {
  check_imports "$1" && check_theorems "$1"
}

if [ "$self_test" -eq 1 ]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  mkdir -p "$tmp/lean/Tartan/Tests" "$tmp/scripts"
  printf 'theorem kept : True := trivial\n' > "$tmp/lean/Tartan/Tests/One.lean"
  printf 'import Tartan.Tests.One\n' > "$tmp/lean/Tartan/Tests.lean"
  printf 'kept\n' > "$tmp/scripts/audited_theorems.txt"
  check_structure "$tmp"

  # A theorem name with a `?` is matched literally, not as an ERE quantifier.
  printf 'theorem kept : True := trivial\ntheorem aref?_kept : True := trivial\n' > "$tmp/lean/Tartan/Tests/One.lean"
  printf 'kept\naref?_kept\n' > "$tmp/scripts/audited_theorems.txt"
  check_structure "$tmp"
  printf 'theorem kept : True := trivial\n' > "$tmp/lean/Tartan/Tests/One.lean"
  printf 'kept\n' > "$tmp/scripts/audited_theorems.txt"

  printf 'theorem other : True := trivial\n' > "$tmp/lean/Tartan/Tests/Two.lean"
  if check_structure "$tmp" >/dev/null 2>&1; then
    echo "check_lean_tests.sh: missing import self-test did not fail" >&2
    exit 1
  fi
  echo "check_lean_tests.sh: missing import self-test caught the orphan module"
  rm "$tmp/lean/Tartan/Tests/Two.lean"

  printf 'kept\nrenamed\n' > "$tmp/scripts/audited_theorems.txt"
  if check_structure "$tmp" >/dev/null 2>&1; then
    echo "check_lean_tests.sh: missing theorem self-test did not fail" >&2
    exit 1
  fi
  echo "check_lean_tests.sh: missing theorem self-test caught the renamed theorem"
  echo "check_lean_tests.sh: self-test passed"
  exit 0
fi

if ! command -v lake >/dev/null 2>&1; then
  echo "check_lean_tests.sh: lake is not on PATH; run scripts/bootstrap_lean.sh" >&2
  exit 2
fi

check_structure "$root"

cd "$root/lean"
lake build TartanTests
for file in Tartan/Tests/*.lean; do
  lake env lean -DwarningAsError=true "$file"
done

echo "check_lean_tests.sh: tests imported, warnings are errors and audited theorems exist"
