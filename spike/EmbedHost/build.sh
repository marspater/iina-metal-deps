#!/bin/sh
# Builds EmbedHost against a libmpv that has the maclayer context.
#   PREFIX=/path/to/prefix ./build.sh [--tsan]
# The prefix must hold lib/libmpv.dylib and include/mpv/client.h.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
: "${PREFIX:?set PREFIX to the install prefix that holds libmpv}"
out="${OUT:-$here/.build}"
name=EmbedHost
flags=""
if [ "${1:-}" = "--tsan" ]; then
    name=EmbedHost-tsan
    flags="-sanitize=thread"
fi

mkdir -p "$out"
# shellcheck disable=SC2086
xcrun swiftc -swift-version 5 -O -g $flags \
    -target arm64-apple-macos27.0 \
    -import-objc-header "$here/Bridging.h" \
    -I "$PREFIX/include" -L "$PREFIX/lib" -lmpv \
    -Xlinker -rpath -Xlinker "$PREFIX/lib" \
    -o "$out/$name" "$here/main.swift"
echo "$out/$name"
