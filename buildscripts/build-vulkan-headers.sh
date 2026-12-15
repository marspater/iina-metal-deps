#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

DEP_NAME="vulkan-headers"
VERSION="${VULKAN_HEADERS_VERSION}"
SRC_DIR="${SOURCES_DIR}/${DEP_NAME}-${VERSION}"

build_for_arch() {
    local arch="$1"
    local build_dir
    build_dir="$(get_build_dir "$DEP_NAME" "$arch")"

    log_step "=== ${DEP_NAME} ${VERSION} — ${arch} ==="
    setup_arch_env "$arch"

    # Header-only package. The install step also lays down share/vulkan/registry/vk.xml,
    # which is what libplacebo and the loader consume.
    cmake_configure "$build_dir" "$SRC_DIR" "$arch" \
        -DVULKAN_HEADERS_ENABLE_TESTS=OFF \
        -DVULKAN_HEADERS_ENABLE_MODULE=OFF \
        -DVULKAN_HEADERS_ENABLE_INSTALL=ON

    cmake --build "$build_dir" -j"$JOBS"
    cmake --install "$build_dir"
}

clone_at_tag "$SRC_DIR" "$VULKAN_HEADERS_REPO" "$VULKAN_HEADERS_TAG" "${DEP_NAME} ${VULKAN_HEADERS_TAG}"
apply_patches "$DEP_NAME" "$SRC_DIR"

for arch in $ARCHS; do build_for_arch "$arch"; done
