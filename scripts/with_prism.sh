#!/bin/sh
# Runs a command with the pinned libprism on the Crystal library path.
#
#   scripts/with_prism.sh shards build
#   scripts/with_prism.sh crystal spec
#
# TARTAN links libprism statically, so nothing extra is needed at run time;
# the library path only matters while compiling.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
"$ROOT/scripts/build_prism.sh" >/dev/null

VERSION="${PRISM_VERSION:-2.2.0}"
LIB="$ROOT/.cache/prism/$VERSION/lib"

# Crystal treats a bare CRYSTAL_LIBRARY_PATH as the whole search path, so the
# default is kept and the prism build is appended to it.
DEFAULT=$(crystal env CRYSTAL_LIBRARY_PATH 2>/dev/null || true)
CRYSTAL_LIBRARY_PATH="$LIB${DEFAULT:+:$DEFAULT}${CRYSTAL_LIBRARY_PATH:+:$CRYSTAL_LIBRARY_PATH}"
export CRYSTAL_LIBRARY_PATH

exec "$@"
