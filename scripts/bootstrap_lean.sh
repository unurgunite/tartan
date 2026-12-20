#!/usr/bin/env bash
# Install the Lean toolchain this repository pins in lean/lean-toolchain.
#
# Usage: scripts/bootstrap_lean.sh [--check|--offline]
#   (no flag)  install elan if needed and the pinned toolchain
#   --check    verify the pinned toolchain is usable, without downloading
#   --offline  like --check, but name the download that offline mode forbids
set -euo pipefail

cd "$(dirname "$0")/.."

toolchain="$(tr -d '[:space:]' < lean/lean-toolchain)"
mode="${1:-install}"

case "$mode" in
  install|--check|--offline) ;;
  *)
    echo "bootstrap_lean.sh: unknown option $mode" >&2
    exit 2
    ;;
esac

toolchain_version="${toolchain##*:}"
toolchain_version="${toolchain_version#v}"

usable() {
  command -v lean >/dev/null 2>&1 || return 1
  command -v lake >/dev/null 2>&1 || return 1
  lean --version 2>/dev/null | grep -q "Lean (version ${toolchain_version}"
}

if usable; then
  echo "Lean $toolchain_version is already installed."
  exit 0
fi

if [ "$mode" = "--check" ]; then
  echo "bootstrap_lean.sh: Lean $toolchain is not available; run scripts/bootstrap_lean.sh" >&2
  exit 2
fi
if [ "$mode" = "--offline" ]; then
  echo "bootstrap_lean.sh: Lean $toolchain is not available and --offline forbids a download" >&2
  exit 2
fi

if ! command -v elan >/dev/null 2>&1; then
  if ! command -v curl >/dev/null 2>&1; then
    echo "bootstrap_lean.sh: curl is required to install elan" >&2
    exit 2
  fi
  curl --proto '=https' --tlsv1.2 -sSf https://raw.githubusercontent.com/leanprover/elan/master/elan-init.sh \
    | sh -s -- -y --no-modify-path --default-toolchain "$toolchain"
fi

export PATH="${ELAN_HOME:-$HOME/.elan}/bin:$PATH"
if ! command -v elan >/dev/null 2>&1; then
  echo "bootstrap_lean.sh: elan is still not on PATH; add ${ELAN_HOME:-$HOME/.elan}/bin" >&2
  exit 2
fi

elan toolchain install "$toolchain"
elan default "$toolchain"

if ! usable; then
  echo "bootstrap_lean.sh: Lean $toolchain did not become usable" >&2
  exit 2
fi
echo "Lean $toolchain_version is ready."
