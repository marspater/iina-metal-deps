#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

DEP_NAME="vulkan-loader"
VERSION="${VULKAN_LOADER_VERSION}"
SRC_DIR="${SOURCES_DIR}/${DEP_NAME}-${VERSION}"

build_for_arch() {
    local arch="$1"
    local build_dir prefix
    build_dir="$(get_build_dir "$DEP_NAME" "$arch")"
    prefix="$(get_prefix "$arch")"

    log_step "=== ${DEP_NAME} ${VERSION} — ${arch} ==="
    setup_arch_env "$arch"

    # UPDATE_DEPS would re-fetch Vulkan-Headers; we build the pinned one instead.
    cmake_configure "$build_dir" "$SRC_DIR" "$arch" \
        -DVULKAN_HEADERS_INSTALL_DIR="$prefix" \
        -DUPDATE_DEPS=OFF \
        -DBUILD_TESTS=OFF

    cmake --build "$build_dir" -j"$JOBS"
    cmake --install "$build_dir"
}

clone_at_tag "$SRC_DIR" "$VULKAN_LOADER_REPO" "$VULKAN_LOADER_TAG" "${DEP_NAME} ${VULKAN_LOADER_TAG}"
apply_patches "$DEP_NAME" "$SRC_DIR"

for arch in $ARCHS; do build_for_arch "$arch"; done
