#!/usr/bin/env bash
# Fail when TARTAN reads less of its own source than the recorded floor.
#
# The floor is a record, not a target: a release that reads more of its own
# source raises it with --write-baseline, and a change that reads less fails
# here instead of quietly lowering the number in the release notes.
set -euo pipefail

root="${TARTAN_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$root"

bin="${TARTAN_BIN:-./bin/tartan}"
baseline="scripts/self_coverage.txt"
write=0
for arg in "$@"; do
  case "$arg" in
    --write-baseline) write=1 ;;
    -h | --help)
      echo "usage: check_self_coverage.sh [--write-baseline]"
      exit 0
      ;;
    *)
      echo "check_self_coverage.sh: unknown option $arg" >&2
      exit 2
      ;;
  esac
done

if [[ ! -x "$bin" ]]; then
  echo "check_self_coverage.sh: no tartan binary at $bin; build with ./scripts/with_prism.sh shards build" >&2
  exit 2
fi

report="$(mktemp)"
trap 'rm -f "$report"' EXIT
"$bin" coverage src --format json > "$report" 2>/dev/null || true

python3 - "$report" "$baseline" "$write" <<'PY'
import json
import sys

report, baseline, write = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
raw = open(report, encoding="utf-8", errors="replace").read()
start = raw.find('{"schema_version"')
if start < 0:
    print("check_self_coverage.sh: tartan coverage src printed no JSON", file=sys.stderr)
    sys.exit(2)

summary = json.loads(raw[start:])["summary"]
values = {
    "total_methods": summary["total_methods"],
    "proven": summary["proven"],
    "refuted": summary["refuted"],
    "cutoff": summary["cutoff"],
}

if write:
    with open(baseline, "w", encoding="utf-8") as handle:
        handle.write("# Self-coverage floor for `tartan coverage src`.\n")
        handle.write("# Raise these numbers when a release reads more of its own source.\n")
        for name, value in values.items():
            handle.write(f"{name}\t{value}\n")
    print(f"check_self_coverage.sh: wrote {baseline} ({values['proven']} proven of {values['total_methods']})")
    sys.exit(0)

recorded = {}
try:
    with open(baseline, encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            name, _, value = line.partition("\t")
            recorded[name] = int(value)
except FileNotFoundError:
    print(f"check_self_coverage.sh: no baseline at {baseline}; run with --write-baseline", file=sys.stderr)
    sys.exit(2)

failures = []
for name in ("proven", "total_methods"):
    if recorded.get(name) is not None and values[name] < recorded[name]:
        failures.append(f"{name} fell from {recorded[name]} to {values[name]}")
for name in ("refuted", "cutoff"):
    if recorded.get(name) is not None and values[name] > recorded[name]:
        failures.append(f"{name} rose from {recorded[name]} to {values[name]}")

for failure in failures:
    print(f"check_self_coverage.sh: {failure}", file=sys.stderr)

if failures:
    sys.exit(1)

print(
    "check_self_coverage.sh: "
    f"{values['total_methods']} methods, {values['proven']} proven, "
    f"{values['refuted']} refuted, {values['cutoff']} cutoff, "
    f"ratio {summary['proven_ratio']}"
)
PY
