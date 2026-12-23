#!/usr/bin/env bash
# Install the Lean toolchain pinned in lean/lean-toolchain and verify its checksum.
set -euo pipefail

root="${TARTAN_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
toolchain="$(tr -d '[:space:]' < "$root/lean/lean-toolchain")"
version="${toolchain##*:}"
version="${version#v}"
if [[ -z "$version" ]]; then
  echo "install_lean.sh: cannot read a version from $root/lean/lean-toolchain" >&2
  exit 1
fi

matches_version() {
  "$1" --version 2>/dev/null | head -n 1 | grep -q "Lean (version $version,"
}

if command -v lean >/dev/null 2>&1 && matches_version "$(command -v lean)"; then
  echo "install_lean.sh: Lean $version is already on PATH"
  exit 0
fi

os="$(uname -s)"
arch="$(uname -m)"
case "$os:$arch" in
  Linux:x86_64|Linux:amd64) asset="lean-$version-linux.tar.zst" ;;
  Linux:aarch64|Linux:arm64) asset="lean-$version-linux_aarch64.tar.zst" ;;
  Darwin:arm64) asset="lean-$version-darwin_aarch64.tar.zst" ;;
  Darwin:x86_64) asset="lean-$version-darwin.tar.zst" ;;
  *)
    echo "install_lean.sh: no Lean release for $os $arch" >&2
    exit 1
    ;;
esac

checksums="$root/.lean-toolchain.sha256"
expected="$(awk -v asset="$asset" '$2 == asset { print $1 }' "$checksums" 2>/dev/null || true)"
if [[ -z "$expected" ]]; then
  echo "install_lean.sh: no checksum for $asset in .lean-toolchain.sha256" >&2
  exit 1
fi

cache="${TARTAN_LEAN_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/tartan/lean}"
target="$cache/v$version"
if [[ -x "$target/bin/lean" ]]; then
  if matches_version "$target/bin/lean"; then
    echo "install_lean.sh: Lean $version is already at $target"
    if [[ -n "${GITHUB_PATH:-}" ]]; then
      echo "$target/bin" >> "$GITHUB_PATH"
    fi
    exit 0
  fi
  echo "install_lean.sh: cached Lean at $target is not $version" >&2
  exit 1
fi

if command -v sha256sum >/dev/null 2>&1; then
  sha256_of() { sha256sum "$1" | awk '{ print $1 }'; }
elif command -v shasum >/dev/null 2>&1; then
  sha256_of() { shasum -a 256 "$1" | awk '{ print $1 }'; }
else
  echo "install_lean.sh: sha256sum or shasum is required" >&2
  exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
url="https://github.com/leanprover/lean4/releases/download/v$version/$asset"
echo "install_lean.sh: downloading $asset"
curl -fsSL --retry 3 -o "$tmp/$asset" "$url"
actual="$(sha256_of "$tmp/$asset")"
if [[ "$actual" != "$expected" ]]; then
  echo "install_lean.sh: checksum mismatch for $asset: expected $expected, got $actual" >&2
  exit 1
fi

tar --zstd -xf "$tmp/$asset" -C "$tmp"
extracted="$(find "$tmp" -maxdepth 1 -mindepth 1 -type d | head -n 1)"
if [[ -z "$extracted" || ! -x "$extracted/bin/lean" ]]; then
  echo "install_lean.sh: $asset did not contain a Lean toolchain" >&2
  exit 1
fi

mkdir -p "$cache"
rm -rf "$target"
mv "$extracted" "$target"
if ! matches_version "$target/bin/lean"; then
  echo "install_lean.sh: installed Lean does not report version $version" >&2
  exit 1
fi

if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "$target/bin" >> "$GITHUB_PATH"
fi
echo "install_lean.sh: installed Lean $version from $asset ($expected)"
