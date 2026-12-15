#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

DEP_NAME="libdovi"
VERSION="${LIBDOVI_VERSION}"
SRC_DIR="${SOURCES_DIR}/${DEP_NAME}-${VERSION}"

# Built with cargo-c, which produces lib/libdovi.dylib, include/libdovi/rpu_parser.h
# and lib/pkgconfig/dovi.pc — the package name libplacebo looks for is "dovi".
build_for_arch() {
    local arch="$1"
    local prefix
    prefix="$(get_prefix "$arch")"

    log_step "=== ${DEP_NAME} ${VERSION} — ${arch} ==="
    setup_arch_env "$arch"

    local target
    target="$(get_host_triple "$arch")"

    # The crate lives in its own directory; dovi_tool's root manifest is a
    # separate package that depends on it by path.
    ( cd "${SRC_DIR}/${LIBDOVI_CRATE}" \
      && cargo cinstall \
            --features capi \
            --release \
            --target "$target" \
            --prefix "$prefix" \
            --library-type cdylib )
}

clone_at_tag "$SRC_DIR" "$LIBDOVI_REPO" "$LIBDOVI_TAG" "${DEP_NAME} ${LIBDOVI_TAG}"
apply_patches "$DEP_NAME" "$SRC_DIR"

for arch in $ARCHS; do build_for_arch "$arch"; done
