#!/usr/bin/env bash
# Installs the pinned helper linters into .cache/helper-tools.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
versions="$root/.helper-tool-versions"
prefix="${TARTAN_HELPER_TOOLS:-$root/.cache/helper-tools}"

if [[ ! -f "$versions" ]]; then
  echo "install_helper_tools.sh: missing $versions" >&2
  exit 2
fi

version_of() {
  local name="$1"
  sed -n "s/^${name}=//p" "$versions" | head -1
}

shellcheck_version="$(version_of shellcheck)"
actionlint_version="$(version_of actionlint)"
rubocop_version="$(version_of rubocop)"
if [[ -z "$shellcheck_version" || -z "$actionlint_version" || -z "$rubocop_version" ]]; then
  echo "install_helper_tools.sh: .helper-tool-versions must set shellcheck, actionlint and rubocop" >&2
  exit 2
fi

case "$(uname -s)" in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  *)
    echo "install_helper_tools.sh: unsupported operating system $(uname -s)" >&2
    exit 2
    ;;
esac
case "$(uname -m)" in
  x86_64 | amd64) arch=x86_64 ;;
  arm64 | aarch64) arch=aarch64 ;;
  *)
    echo "install_helper_tools.sh: unsupported architecture $(uname -m)" >&2
    exit 2
    ;;
esac

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

download() {
  local url="$1" target="$2"
  curl -fsSL --retry 3 -o "$target" "$url"
}

shellcheck_archive="shellcheck-v${shellcheck_version}.${os}.${arch}.tar.xz"
case "${os}.${arch}" in
  darwin.aarch64) shellcheck_sha=bbd2f14826328eee7679da7221f2bc3afb011f6a928b848c80c321f6046ddf81 ;;
  darwin.x86_64) shellcheck_sha=ef27684f23279d112d8ad84e0823642e43f838993bbb8c0963db9b58a90464c2 ;;
  linux.x86_64) shellcheck_sha=6c881ab0698e4e6ea235245f22832860544f17ba386442fe7e9d629f8cbedf87 ;;
  linux.aarch64) shellcheck_sha=324a7e89de8fa2aed0d0c28f3dab59cf84c6d74264022c00c22af665ed1a09bb ;;
  *)
    echo "install_helper_tools.sh: no shellcheck archive for ${os}.${arch}" >&2
    exit 2
    ;;
esac

actionlint_os="$os"
case "$arch" in
  x86_64) actionlint_arch=amd64 ;;
  aarch64) actionlint_arch=arm64 ;;
esac
actionlint_archive="actionlint_${actionlint_version}_${actionlint_os}_${actionlint_arch}.tar.gz"
case "${actionlint_os}.${actionlint_arch}" in
  darwin.amd64) actionlint_sha=5b44c3bc2255115c9b69e30efc0fecdf498fdb63c5d58e17084fd5f16324c644 ;;
  darwin.arm64) actionlint_sha=aba9ced2dee8d27fecca3dc7feb1a7f9a52caefa1eb46f3271ea66b6e0e6953f ;;
  linux.amd64) actionlint_sha=8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8 ;;
  linux.arm64) actionlint_sha=325e971b6ba9bfa504672e29be93c24981eeb1c07576d730e9f7c8805afff0c6 ;;
  *)
    echo "install_helper_tools.sh: no actionlint archive for ${actionlint_os}.${actionlint_arch}" >&2
    exit 2
    ;;
esac

mkdir -p "$prefix/bin" "$prefix/bundle"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if [[ ! -x "$prefix/bin/shellcheck" ]] || ! "$prefix/bin/shellcheck" --version 2>/dev/null | grep -q "version: ${shellcheck_version}"; then
  download "https://github.com/koalaman/shellcheck/releases/download/v${shellcheck_version}/${shellcheck_archive}" "$tmp/$shellcheck_archive"
  actual="$(sha256_of "$tmp/$shellcheck_archive")"
  if [[ "$actual" != "$shellcheck_sha" ]]; then
    echo "install_helper_tools.sh: shellcheck checksum mismatch: got $actual, expected $shellcheck_sha" >&2
    exit 2
  fi
  tar -xf "$tmp/$shellcheck_archive" -C "$tmp"
  install -m 0755 "$tmp/shellcheck-v${shellcheck_version}/shellcheck" "$prefix/bin/shellcheck"
fi

if [[ ! -x "$prefix/bin/actionlint" ]] || ! "$prefix/bin/actionlint" --version 2>/dev/null | grep -q "^${actionlint_version}$"; then
  download "https://github.com/rhysd/actionlint/releases/download/v${actionlint_version}/${actionlint_archive}" "$tmp/$actionlint_archive"
  actual="$(sha256_of "$tmp/$actionlint_archive")"
  if [[ "$actual" != "$actionlint_sha" ]]; then
    echo "install_helper_tools.sh: actionlint checksum mismatch: got $actual, expected $actionlint_sha" >&2
    exit 2
  fi
  tar -xzf "$tmp/$actionlint_archive" -C "$tmp" actionlint
  install -m 0755 "$tmp/actionlint" "$prefix/bin/actionlint"
fi

if ! command -v bundle >/dev/null 2>&1; then
  echo "install_helper_tools.sh: bundler is required to install rubocop ${rubocop_version}" >&2
  exit 2
fi
if [[ ! -f "$root/Gemfile" || ! -f "$root/Gemfile.lock" ]]; then
  echo "install_helper_tools.sh: missing Gemfile or Gemfile.lock" >&2
  exit 2
fi

export BUNDLE_GEMFILE="$root/Gemfile"
export BUNDLE_PATH="$prefix/bundle"
installed_rubocop="$(bundle exec rubocop --version 2>/dev/null || true)"
if [[ "$installed_rubocop" != "$rubocop_version" ]]; then
  bundle install >/dev/null
fi

cat > "$prefix/env.sh" <<EOF
export PATH="$prefix/bin:\$PATH"
export BUNDLE_GEMFILE="$root/Gemfile"
export BUNDLE_PATH="$prefix/bundle"
EOF

cat > "$prefix/versions" <<EOF
shellcheck=${shellcheck_version}
actionlint=${actionlint_version}
rubocop=${rubocop_version}
EOF

if [[ "${1:-}" == "--check" ]]; then
  problems=()
  "$prefix/bin/shellcheck" --version 2>/dev/null | grep -q "version: ${shellcheck_version}" || problems+=("shellcheck is not ${shellcheck_version}")
  "$prefix/bin/actionlint" --version 2>/dev/null | grep -q "^${actionlint_version}$" || problems+=("actionlint is not ${actionlint_version}")
  installed_rubocop="$(BUNDLE_GEMFILE="$root/Gemfile" BUNDLE_PATH="$prefix/bundle" bundle exec rubocop --version 2>/dev/null || true)"
  [[ "$installed_rubocop" == "$rubocop_version" ]] || problems+=("rubocop is not ${rubocop_version}")
  if [[ ${#problems[@]} -gt 0 ]]; then
    echo "install_helper_tools.sh: cached tools do not match .helper-tool-versions: ${problems[*]}" >&2
    exit 2
  fi
  echo "cached helper tools match shellcheck ${shellcheck_version}, actionlint ${actionlint_version}, rubocop ${rubocop_version}"
  exit 0
fi

if [[ $# -gt 0 ]]; then
  echo "install_helper_tools.sh: unknown option $1" >&2
  exit 2
fi

echo "install_helper_tools.sh: installed shellcheck ${shellcheck_version}, actionlint ${actionlint_version}, rubocop ${rubocop_version}"
