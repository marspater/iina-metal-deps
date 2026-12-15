#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

DEP_NAME="spirv-tools"
VERSION="${SPIRV_TOOLS_VERSION}"
SRC_DIR="${SOURCES_DIR}/${DEP_NAME}-${VERSION}"

# SPIRV-Tools generates its grammar tables from a SPIRV-Headers checkout, which
# it does not vendor and does not fetch itself.
HEADERS_SRC_DIR="${SOURCES_DIR}/spirv-headers-${SPIRV_HEADERS_VERSION}"

build_for_arch() {
    local arch="$1"
    local build_dir
    build_dir="$(get_build_dir "$DEP_NAME" "$arch")"

    log_step "=== ${DEP_NAME} ${VERSION} — ${arch} ==="
    setup_arch_env "$arch"

    # Static on purpose: Mesa links this into the Vulkan driver, and the driver
    # has to load with nothing but system libraries beside it. The command line
    # tools are not needed, only the library.
    cmake_configure "$build_dir" "$SRC_DIR" "$arch" \
        -DBUILD_SHARED_LIBS=OFF \
        -DSPIRV_SKIP_TESTS=ON \
        -DSPIRV_SKIP_EXECUTABLES=ON \
        -DSPIRV-Headers_SOURCE_DIR="$HEADERS_SRC_DIR"

    cmake --build "$build_dir" -j"$JOBS"
    cmake --install "$build_dir"
}

clone_at_tag "$HEADERS_SRC_DIR" "$SPIRV_HEADERS_REPO" "$SPIRV_HEADERS_TAG" "spirv-headers ${SPIRV_HEADERS_TAG}"
clone_at_tag "$SRC_DIR" "$SPIRV_TOOLS_REPO" "$SPIRV_TOOLS_TAG" "${DEP_NAME} ${SPIRV_TOOLS_TAG}"

apply_patches "$DEP_NAME" "$SRC_DIR"

for arch in $ARCHS; do build_for_arch "$arch"; done
