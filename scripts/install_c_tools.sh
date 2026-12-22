#!/usr/bin/env bash
set -euo pipefail

# Installs the pinned C analysis tools into .cache/c-tools and writes
# .cache/c-tools/env.sh, which scripts/c_tooling.sh sources when it exists.
# Versions live in .c-tooling-versions so CI and a laptop run the same ones.

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
prefix="$root/.cache/c-tools"
versions="$root/.c-tooling-versions"

check_only=0
if [ $# -gt 0 ]; then
  case "$1" in
    --check) check_only=1 ;;
    *)
      echo "install_c_tools.sh: unknown option $1" >&2
      exit 2
      ;;
  esac
  if [ $# -gt 1 ]; then
    echo "install_c_tools.sh: unknown option $2" >&2
    exit 2
  fi
fi

read_version() {
  sed -n "s/^$1=//p" "$versions" | head -n 1
}

clang_format_version="$(read_version clang_format)"
clang_tidy_version="$(read_version clang_tidy)"
cppcheck_version="$(read_version cppcheck)"
for value in "$clang_format_version" "$clang_tidy_version" "$cppcheck_version"; do
  if [ -z "$value" ]; then
    echo "install_c_tools.sh: .c-tooling-versions is missing a version" >&2
    exit 2
  fi
done

cppcheck_bin="$prefix/cppcheck/bin/cppcheck"
installed_cppcheck() {
  if [ -x "$cppcheck_bin" ]; then
    # A copied binary reads its checks from cfg next to it; without that it refuses to run.
    if [ -L "$cppcheck_bin" ] || [ -d "$prefix/cppcheck/bin/cfg" ]; then
      "$cppcheck_bin" --version 2>/dev/null | sed -n 's/^Cppcheck //p'
    fi
  fi
}

installed_clang_format() {
  "$prefix/bin/clang-format" --version 2>/dev/null | sed -n 's/.*version \([0-9][0-9.]*\).*/\1/p'
}

installed_clang_tidy() {
  "$prefix/bin/clang-tidy" --version 2>/dev/null | sed -n 's/.*version \([0-9][0-9.]*\).*/\1/p'
}

if [ "$check_only" -eq 1 ]; then
  actual_format="$(installed_clang_format)"
  actual_tidy="$(installed_clang_tidy)"
  actual_cppcheck="$(installed_cppcheck)"
  if [ "$actual_format" != "$clang_format_version" ] || [ "$actual_tidy" != "$clang_tidy_version" ] ||
    [ "$actual_cppcheck" != "$cppcheck_version" ] || [ ! -f "$prefix/env.sh" ]; then
    echo "install_c_tools.sh: cached tools do not match .c-tooling-versions:" \
      "clang-format=$actual_format (expected $clang_format_version)," \
      "clang-tidy=$actual_tidy (expected $clang_tidy_version)," \
      "cppcheck=$actual_cppcheck (expected $cppcheck_version)" >&2
    exit 2
  fi
  echo "install_c_tools.sh: cached tools match clang-format $clang_format_version, clang-tidy $clang_tidy_version, cppcheck $cppcheck_version"
  exit 0
fi

mkdir -p "$prefix/bin"
if ! command -v ruby >/dev/null 2>&1; then
  echo "install_c_tools.sh: ruby is required to install the pinned clang tools" >&2
  exit 2
fi
ruby "$root/scripts/install_clang_wheels.rb" "$prefix" "$clang_format_version" "$clang_tidy_version"

if [ "$(installed_cppcheck)" != "$cppcheck_version" ]; then
  if command -v cppcheck >/dev/null 2>&1 &&
    [ "$(cppcheck --version 2>/dev/null | sed -n 's/^Cppcheck //p')" = "$cppcheck_version" ]; then
    # A developer who already has the pinned release gets a link, not a build.
    mkdir -p "$prefix/cppcheck/bin"
    ln -sf "$(command -v cppcheck)" "$cppcheck_bin"
  else
    source_dir="$prefix/src/cppcheck-$cppcheck_version"
    if [ ! -d "$source_dir" ]; then
      mkdir -p "$prefix/src"
      curl -fsSL -o "$prefix/src/cppcheck.tgz" \
        "https://github.com/danmar/cppcheck/archive/refs/tags/$cppcheck_version.tar.gz"
      tar xzf "$prefix/src/cppcheck.tgz" -C "$prefix/src"
    fi
    make -C "$source_dir" -j "$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)" \
      MATCHCOMPILER=yes CXXFLAGS="-O2" >/dev/null 2>&1
    mkdir -p "$prefix/cppcheck/bin"
    cp "$source_dir/cppcheck" "$cppcheck_bin"
    rm -rf "$prefix/cppcheck/bin/cfg"
    cp -R "$source_dir/cfg" "$prefix/cppcheck/bin/cfg"
  fi
fi

cat > "$prefix/env.sh" <<ENV
# Written by scripts/install_c_tools.sh; source it to use the pinned tools.
: "\${TARTAN_CLANG_FORMAT:=$prefix/bin/clang-format}"
: "\${TARTAN_CLANG_TIDY:=$prefix/bin/clang-tidy}"
: "\${TARTAN_CPPCHECK:=$cppcheck_bin}"
export TARTAN_CLANG_FORMAT TARTAN_CLANG_TIDY TARTAN_CPPCHECK
ENV

echo "install_c_tools.sh: clang-format $clang_format_version, clang-tidy $clang_tidy_version, cppcheck $cppcheck_version"
echo "install_c_tools.sh: run '. $prefix/env.sh' or let scripts/c_tooling.sh source it"
