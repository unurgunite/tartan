#!/usr/bin/env python3
"""Refuse a pull request that weakens the checks.

The workflow runs this script from the base branch under pull_request_target
with a read-only token. It never executes code from the pull request: the
merge is computed as data with git merge-tree and both trees are read through
git archive.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
AUDIT_FILE = "scripts/audited_theorems.txt"
COVERAGE_FILE = ".tartan/coverage-baseline.json"
BENCH_FILE = "scripts/benchmarks.txt"
CI_FILE = ".github/workflows/ci.yml"
HELD_FILE = "scripts/held_verdicts.txt"
HOLES_FILE = "scripts/known_holes.txt"
SUPPRESSION_PATTERNS = (
    "# ameba:disable",
    "# rubocop:disable",
    "# catalyst:disable",
    "// NOLINT",
    "# noqa",
    "# type: ignore",
)
REQUIRED_PREFIXES = ("corpus/", "spec/fixtures/", "docs/adr/")
REQUIRED_ROOT_DOCS = (
    "README.md",
    "CHANGELOG.md",
    "THREAT-MODEL.md",
    "CONTRACTS.md",
    "COVERAGE.md",
    "DIAGNOSTICS.md",
    "SEMANTICS.md",
    "SERVER.md",
    "MUTATIONS.md",
    "FIDELITY.md",
    "ZJIT.md",
    "YJIT.md",
    "CRUBY-CORPUS.md",
    "TOOLCHAIN.md",
    "TRUST.md",
)


class CheckFailed(Exception):
    pass


def run(*args, check=True):
    result = subprocess.run(args, cwd=ROOT, text=True, capture_output=True)
    if check and result.returncode != 0:
        raise CheckFailed(f"{' '.join(args)} failed: {result.stderr.strip()}")
    return result


def resolve(rev):
    result = run("git", "rev-parse", "--verify", f"{rev}^{{commit}}", check=False)
    if result.returncode != 0:
        raise CheckFailed(f"unknown revision: {rev}")
    return result.stdout.strip()


def merged_tree(base, head):
    result = run("git", "merge-tree", "--write-tree", base, head, check=False)
    if result.returncode != 0:
        raise CheckFailed("the pull request does not merge cleanly; resolve the conflict first")
    return result.stdout.strip().splitlines()[0]


def extract(tree, destination):
    result = subprocess.run(
        ("git", "archive", "--format=tar", tree),
        cwd=ROOT,
        capture_output=True,
    )
    if result.returncode != 0:
        raise CheckFailed(f"git archive {tree} failed: {result.stderr.decode(errors='replace').strip()}")
    archive = result.stdout
    with tempfile.NamedTemporaryFile(suffix=".tar") as handle:
        handle.write(archive)
        handle.flush()
        with tarfile.open(handle.name, "r") as tar:
            tar.extractall(destination, filter="data")


def read_text(root, relative):
    path = root / relative
    if not path.is_file():
        return None
    return path.read_text(encoding="utf-8", errors="replace")


def walk_files(root):
    return [
        path.relative_to(root)
        for path in root.rglob("*")
        if path.is_file() and ".git" not in path.parts
    ]


def count_pattern(root, pattern, suffixes):
    total = 0
    expression = re.compile(pattern)
    for relative in walk_files(root):
        if relative.suffix not in suffixes:
            continue
        text = read_text(root, relative) or ""
        total += len(expression.findall(text))
    return total


def strip_lean_comments(text):
    kept = []
    depth = 0
    index = 0
    while index < len(text):
        if text.startswith("/-", index):
            depth += 1
            index += 2
        elif depth and text.startswith("-/", index):
            depth -= 1
            index += 2
        elif depth == 0 and text.startswith("--", index):
            newline = text.find("\n", index)
            index = len(text) if newline == -1 else newline
        elif depth:
            index += 1
        else:
            kept.append(text[index])
            index += 1
    return "".join(kept)


def lean_axioms(root):
    total = 0
    for relative in walk_files(root):
        if relative.suffix != ".lean" or relative.parts[0] != "lean":
            continue
        text = strip_lean_comments(read_text(root, relative) or "")
        total += len(re.findall(r"^\s*(?:axiom|constant)\b", text, flags=re.M))
        total += len(re.findall(r"\b(?:sorry|admit)\b", text))
    return total


def registry_rows(root, relative):
    text = read_text(root, relative)
    if text is None:
        raise CheckFailed(f"{relative} is missing")
    rows = {}
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        cells = line.split("\t")
        if len(cells) >= 3:
            rows[(cells[0], cells[1])] = cells[2]
    return rows


def known_holes(root):
    text = read_text(root, HOLES_FILE)
    if text is None:
        raise CheckFailed(f"{HOLES_FILE} is missing")
    rows = registry_rows(root, HOLES_FILE)
    count = None
    for line in text.splitlines():
        if line.startswith("holes\t"):
            try:
                count = int(line.split("\t", 1)[1])
            except ValueError:
                raise CheckFailed(f"{HOLES_FILE} has a malformed holes header")
    if count is None:
        raise CheckFailed(f"{HOLES_FILE} has no holes header")
    if count != len(rows):
        raise CheckFailed(f"{HOLES_FILE} says {count} holes but lists {len(rows)}")
    return rows


def coverage_summary(root):
    text = read_text(root, COVERAGE_FILE)
    if text is None:
        raise CheckFailed(f"{COVERAGE_FILE} is missing")
    try:
        document = json.loads(text)
    except json.JSONDecodeError as error:
        raise CheckFailed(f"{COVERAGE_FILE} is not valid JSON: {error}")
    summary = document.get("summary")
    if not isinstance(summary, dict):
        raise CheckFailed(f"{COVERAGE_FILE} has no summary")
    return summary


def benchmark_budgets(root):
    text = read_text(root, BENCH_FILE)
    if text is None:
        raise CheckFailed(f"{BENCH_FILE} is missing")
    budgets = {}
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) != 2:
            continue
        name, value = fields
        try:
            budgets[name] = int(value)
        except ValueError:
            raise CheckFailed(f"{BENCH_FILE} has a non-numeric budget: {line}")
    return budgets


def ci_jobs(root):
    text = read_text(root, CI_FILE)
    if text is None:
        raise CheckFailed(f"{CI_FILE} is missing")
    jobs = set()
    inside = False
    for line in text.splitlines():
        if re.match(r"^jobs:\s*$", line):
            inside = True
            continue
        if inside and re.match(r"^\S", line):
            break
        match = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
        if inside and match:
            jobs.add(match.group(1))
    if not jobs:
        raise CheckFailed(f"{CI_FILE} has no jobs")
    return jobs


def audited_theorems(root):
    text = read_text(root, AUDIT_FILE)
    if text is None:
        raise CheckFailed(f"{AUDIT_FILE} is missing")
    names = {line.strip() for line in text.splitlines() if line.strip() and not line.startswith("#")}
    if not names:
        raise CheckFailed(f"{AUDIT_FILE} is empty")
    lean_text = "\n".join((read_text(root, relative) or "") for relative in walk_files(root) if relative.suffix == ".lean")
    missing = sorted(name for name in names if not re.search(rf"\btheorem\s+{re.escape(name)}\b", lean_text))
    if missing:
        raise CheckFailed("audited theorems are missing: " + ", ".join(missing))
    return names


def required_files(base, merged, failures):
    base_files = {str(relative) for relative in walk_files(base)}
    merged_files = {str(relative) for relative in walk_files(merged)}
    missing = []
    for relative in base_files:
        if relative.startswith(REQUIRED_PREFIXES) or relative in REQUIRED_ROOT_DOCS:
            if relative not in merged_files:
                missing.append(relative)
    if missing:
        failures.append("removed guarded files: " + ", ".join(sorted(missing)))


def compare(base, merged, failures):
    base_specs = count_pattern(base, r"^\s*(?:it|example)\s+['\"]", {".cr"})
    merged_specs = count_pattern(merged, r"^\s*(?:it|example)\s+['\"]", {".cr"})
    if merged_specs < base_specs:
        failures.append(f"fewer Crystal examples: {base_specs} -> {merged_specs}")

    base_lean_tests = count_pattern(base, r"^\s*theorem\s+", {".lean"})
    merged_lean_tests = count_pattern(merged, r"^\s*theorem\s+", {".lean"})
    if merged_lean_tests < base_lean_tests:
        failures.append(f"fewer Lean theorems: {base_lean_tests} -> {merged_lean_tests}")

    base_axioms = lean_axioms(base)
    merged_axioms = lean_axioms(merged)
    if merged_axioms > base_axioms:
        failures.append(f"new sorry, admit or custom axiom: {base_axioms} -> {merged_axioms}")

    base_suppressions = count_pattern(base, "|".join(re.escape(item) for item in SUPPRESSION_PATTERNS), {".cr", ".rb", ".py", ".sh", ".yml", ".yaml"})
    merged_suppressions = count_pattern(merged, "|".join(re.escape(item) for item in SUPPRESSION_PATTERNS), {".cr", ".rb", ".py", ".sh", ".yml", ".yaml"})
    if merged_suppressions > base_suppressions:
        failures.append(f"new lint suppression: {base_suppressions} -> {merged_suppressions}")

    base_coverage = coverage_summary(base)
    merged_coverage = coverage_summary(merged)
    if merged_coverage.get("proven", 0) < base_coverage.get("proven", 0):
        failures.append(f"coverage baseline proved fell: {base_coverage.get('proven')} -> {merged_coverage.get('proven')}")
    if merged_coverage.get("effective_proven_ratio", 0) < base_coverage.get("effective_proven_ratio", 0):
        failures.append(
            "coverage baseline effective ratio fell: "
            f"{base_coverage.get('effective_proven_ratio')} -> {merged_coverage.get('effective_proven_ratio')}"
        )

    base_budgets = benchmark_budgets(base)
    merged_budgets = benchmark_budgets(merged)
    for name, value in base_budgets.items():
        if name not in merged_budgets:
            failures.append(f"benchmark budget removed: {name}")
        elif merged_budgets[name] > value:
            failures.append(f"benchmark budget raised: {name} {value} -> {merged_budgets[name]}")

    base_jobs = ci_jobs(base)
    merged_jobs = ci_jobs(merged)
    lost_jobs = sorted(base_jobs - merged_jobs)
    if lost_jobs:
        failures.append("CI jobs removed: " + ", ".join(lost_jobs))

    base_theorems = audited_theorems(base)
    merged_theorems = audited_theorems(merged)
    lost_theorems = sorted(base_theorems - merged_theorems)
    if lost_theorems:
        failures.append("audited theorem list shrank: " + ", ".join(lost_theorems))

    base_held = {} if read_text(base, HELD_FILE) is None else registry_rows(base, HELD_FILE)
    merged_held = registry_rows(merged, HELD_FILE)
    for key, verdict in base_held.items():
        if key not in merged_held:
            failures.append(f"held verdict removed: {key[0]} {key[1]}")
        elif merged_held[key] != verdict:
            failures.append(
                f"held verdict weakened: {key[0]} {key[1]} {verdict} -> {merged_held[key]}"
            )

    base_holes = {} if read_text(base, HOLES_FILE) is None else known_holes(base)
    merged_holes = known_holes(merged)
    added_holes = sorted(set(merged_holes) - set(base_holes))
    if added_holes:
        failures.append("known holes grew: " + ", ".join(f"{path} {symbol}" for path, symbol in added_holes))

    required_files(base, merged, failures)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, help="base commit of the pull request")
    parser.add_argument("--head", required=True, help="head commit of the pull request")
    args = parser.parse_args()

    try:
        base_sha = resolve(args.base)
        head_sha = resolve(args.head)
        tree = merged_tree(base_sha, head_sha)
        with tempfile.TemporaryDirectory(prefix="tartan-not-weakened-") as work:
            base_dir = Path(work) / "base"
            merged_dir = Path(work) / "merged"
            base_dir.mkdir()
            merged_dir.mkdir()
            extract(base_sha, base_dir)
            extract(tree, merged_dir)
            failures = []
            compare(base_dir, merged_dir, failures)
    except CheckFailed as error:
        print(f"not-weakened: {error}", file=sys.stderr)
        return 1

    if failures:
        for failure in failures:
            print(f"not-weakened: {failure}", file=sys.stderr)
        return 1
    print("not-weakened: no recorded result, check or theorem was weakened")
    return 0


if __name__ == "__main__":
    sys.exit(main())
