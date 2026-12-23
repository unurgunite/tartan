#!/usr/bin/env bash
# Lints the helper Ruby scripts, shell scripts and GitHub workflows with the pinned tools.
set -euo pipefail

root="${TARTAN_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

case "${1:-}" in
  "" | --self-test) ;;
  --help | -h)
    echo "Usage: ./scripts/lint_helpers.sh [--self-test]"
    echo "Runs shellcheck, actionlint and Bundler-installed rubocop with the versions pinned in .helper-tool-versions and Gemfile."
    exit 0
    ;;
  *)
    echo "lint_helpers.sh: unknown option $1" >&2
    exit 2
    ;;
esac
if [[ $# -gt 1 ]]; then
  echo "lint_helpers.sh: unknown option $2" >&2
  exit 2
fi

if [[ -f "$root/.cache/helper-tools/env.sh" ]]; then
  # shellcheck disable=SC1091
  . "$root/.cache/helper-tools/env.sh"
fi

for tool in shellcheck actionlint; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "lint_helpers.sh: $tool is not on PATH; run ./scripts/install_helper_tools.sh" >&2
    exit 2
  fi
done
if ! command -v bundle >/dev/null 2>&1; then
  echo "lint_helpers.sh: bundle is not on PATH; run ./scripts/install_helper_tools.sh" >&2
  exit 2
fi
export BUNDLE_GEMFILE="${BUNDLE_GEMFILE:-$root/Gemfile}"
if ! bundle exec rubocop --version >/dev/null 2>&1; then
  echo "lint_helpers.sh: rubocop is not available through Bundler; run ./scripts/install_helper_tools.sh" >&2
  exit 2
fi

lint_shell() {
  local target="$1"
  local files=("$target"/scripts/*.sh)
  if [[ ! -e "${files[0]}" ]]; then
    return 0
  fi
  shellcheck "${files[@]}"
}

lint_workflows() {
  local target="$1"
  local files=("$target"/.github/workflows/*.yml)
  if [[ ! -e "${files[0]}" ]]; then
    return 0
  fi
  actionlint "${files[@]}"
}

lint_ruby() {
  local target="$1"
  local config="$target/.rubocop.yml"
  if [[ ! -f "$config" || ! -d "$target/scripts" ]]; then
    return 0
  fi
  bundle exec rubocop --config "$config" --format simple "$target/scripts"
}

if [[ "${1:-}" == "--self-test" ]]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  mkdir -p "$tmp/scripts" "$tmp/.github/workflows"
  cp "$root/.rubocop.yml" "$tmp/.rubocop.yml"
  cat > "$tmp/scripts/bad.sh" <<'SH'
#!/usr/bin/env bash
echo $1
SH
  printf 'value=1\n' > "$tmp/scripts/bad.rb"
  printf 'name: bad\non: push\njobs:\n  bad:\n    steps:\n      - run: echo hi\n' > "$tmp/.github/workflows/bad.yml"

  caught=0
  if lint_shell "$tmp" >/dev/null 2>&1; then
    echo "lint_helpers.sh: self-test missed the shell issue" >&2
    exit 1
  fi
  caught=$((caught + 1))
  if lint_workflows "$tmp" >/dev/null 2>&1; then
    echo "lint_helpers.sh: self-test missed the workflow issue" >&2
    exit 1
  fi
  caught=$((caught + 1))
  if lint_ruby "$tmp" >/dev/null 2>&1; then
    echo "lint_helpers.sh: self-test missed the Ruby issue" >&2
    exit 1
  fi
  caught=$((caught + 1))
  echo "lint_helpers.sh: self-test caught ${caught} bad files"
  exit 0
fi

lint_shell "$root"
lint_workflows "$root"
lint_ruby "$root"
echo "lint_helpers.sh: helper scripts, workflows and Ruby are clean"
