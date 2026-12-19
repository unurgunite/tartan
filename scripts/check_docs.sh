#!/usr/bin/env bash
# Run the CLI examples marked `docs-check` in README.md.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

tartan="${TARTAN_BIN:-./bin/tartan}"
if [[ ! -x "$tartan" ]]; then
  echo "check_docs.sh: $tartan is missing; build the binary first" >&2
  exit 2
fi

start='<!-- docs-check:start -->'
finish='<!-- docs-check:end -->'
commands="$(sed -n "/${start}/,/${finish}/p" README.md | sed '1d;$d' | sed '/^[[:space:]]*$/d')"

if [[ -z "$commands" ]]; then
  echo "check_docs.sh: no commands between $start and $finish in README.md" >&2
  exit 2
fi

while IFS= read -r command; do
  case "$command" in
    \#*|'') continue ;;
    '`'*|shell) continue ;;
  esac
  if [[ "$command" == ./bin/tartan* ]]; then
    command="${tartan}${command#./bin/tartan}"
  fi
  echo "check_docs.sh: $command"
  if ! bash -c "$command"; then
    echo "check_docs.sh: documented command failed: $command" >&2
    exit 1
  fi
done <<< "$commands"

echo "check_docs.sh: documented commands passed"
