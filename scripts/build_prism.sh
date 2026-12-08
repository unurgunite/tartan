#!/bin/sh
# Builds the pinned libprism into .cache/prism/<version>.
#
# Prism is a C parser library. TARTAN links it statically, so a released
# binary carries the parser inside itself and needs nothing at run time.
# This script only has to run once per version on a development machine.
set -eu

VERSION="${PRISM_VERSION:-2.2.0}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEST="$ROOT/.cache/prism/$VERSION"

if [ -f "$DEST/lib/libprism.a" ]; then
  exit 0
fi

WORK="$ROOT/.cache/prism/build-$VERSION"
mkdir -p "$WORK"
cd "$WORK"

if [ ! -d "prism-$VERSION" ]; then
  if [ ! -f "prism-$VERSION.gem" ]; then
    gem fetch prism --version "$VERSION" --platform ruby
  fi
  gem unpack "prism-$VERSION.gem"
fi

cd "prism-$VERSION"

if [ ! -f build/libprism.a ]; then
  jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
  make static -j"$jobs"
fi

mkdir -p "$DEST/lib" "$DEST/include"
cp build/libprism.a "$DEST/lib/libprism.a"
cp -R include/prism "$DEST/include/prism"
cp include/prism.h "$DEST/include/prism.h"
cp config.yml "$DEST/config.yml"
cp LICENSE.md "$DEST/LICENSE.md"

echo "libprism $VERSION -> $DEST"
