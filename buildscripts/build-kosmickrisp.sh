#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

DEP_NAME="mesa"
VERSION="${MESA_VERSION}"
SRC_DIR="${SOURCES_DIR}/${DEP_NAME}-${VERSION}"

# KosmicKrisp is built on Metal 4, which is macOS 26 and up. The rest of the
# drop stays at the lowest target the libraries allow; the driver alone is
# raised, so it keeps loading whatever the app's own floor is.
MESA_MACOSX_DEPLOYMENT_TARGET="${MESA_MIN_MACOS}"

LLVM_MIN_VERSION="20.1.8"
LLVM_SUFFIX_RE="^[0-9]+\.[0-9]+\.[0-9]+"   # macOS reports 23.1.7_1 for keg builds

# LLVM and libclc are build-time tools for Mesa; neither may end up linked into
# the driver. Homebrew's llvm is keg-only, so it is put first on PATH here.
setup_mesa_llvm() {
    local llvm_prefix="${LLVM_PREFIX:-}"
    if [ -z "$llvm_prefix" ]; then
        llvm_prefix="$(brew --prefix llvm 2>/dev/null || true)"
    fi
    if [ -z "$llvm_prefix" ] || [ ! -x "${llvm_prefix}/bin/llvm-config" ]; then
        echo "ERROR: llvm-config not found — brew install llvm, or set LLVM_PREFIX" >&2
        exit 1
    fi
    export LLVM_PREFIX="$llvm_prefix"
    export LLVM_CONFIG="${llvm_prefix}/bin/llvm-config"
    export PATH="${llvm_prefix}/bin:${PATH}"
    # This clang defaults to the Command Line Tools SDK. With Xcode's SDK in an include path as well, libc++ does not
    # find its own headers.
    export SDKROOT="$MACOS_SDK"

    local version
    version="$("$LLVM_CONFIG" --version)"
    if [ "$(printf '%s\n%s\n' "$LLVM_MIN_VERSION" "$version" | sort -V | head -n 1)" != "$LLVM_MIN_VERSION" ]; then
        echo "ERROR: llvm ${version} is older than ${LLVM_MIN_VERSION}" >&2
        exit 1
    fi
    log_step "llvm-config ${version} (${LLVM_CONFIG})"
}

# Mesa generates C with Python and needs mako, packaging and pyyaml. Those live
# in a virtualenv: MESA_PYTHON_VENV names it, and a scratch/venv beside the main
# checkout is used when it exists, whether this tree is that checkout or a
# worktree of it.
setup_mesa_python() {
    local venv="${MESA_PYTHON_VENV:-}"
    if [ -z "$venv" ]; then
        local candidate
        for candidate in "${ROOT_DIR}/../scratch/venv" "${ROOT_DIR}/../../../scratch/venv"; do
            if [ -x "${candidate}/bin/python3" ]; then
                venv="$candidate"
                break
            fi
        done
    fi
    if [ -n "$venv" ] && [ -x "${venv}/bin/python3" ]; then
        export PATH="${venv}/bin:${PATH}"
        log_step "python: ${venv}/bin/python3"
    fi
    if ! python3 -c 'import mako, packaging, yaml' 2>/dev/null; then
        echo "ERROR: python3 is missing mako, packaging or pyyaml — set MESA_PYTHON_VENV" >&2
        exit 1
    fi
}

# Mesa's shader-compiler path needs SPIRV-LLVM-Translator's library, which
# Homebrew packages as a shared library only used while building. SPIRV-Tools is
# taken from this build instead (static), so the driver links nothing outside
# itself and the system.
setup_mesa_spirv_translator() {
    local translator_prefix="${SPIRV_LLVM_PREFIX:-}"
    if [ -z "$translator_prefix" ]; then
        translator_prefix="$(brew --prefix spirv-llvm-translator 2>/dev/null || true)"
    fi
    if [ -z "$translator_prefix" ] || [ ! -d "${translator_prefix}/lib/pkgconfig" ]; then
        echo "ERROR: SPIRV-LLVM-Translator not found — brew install spirv-llvm-translator, or set SPIRV_LLVM_PREFIX" >&2
        exit 1
    fi
    export SPIRV_LLVM_PREFIX="$translator_prefix"
    MESA_PKG_CONFIG_EXTRA="${translator_prefix}/lib/pkgconfig"
    if ! PKG_CONFIG_PATH="${MESA_PKG_CONFIG_EXTRA}" pkg-config --exists LLVMSPIRVLib; then
        echo "ERROR: LLVMSPIRVLib.pc not found under ${translator_prefix}" >&2
        exit 1
    fi
    log_step "LLVMSPIRVLib $(PKG_CONFIG_PATH="${MESA_PKG_CONFIG_EXTRA}" pkg-config --modversion LLVMSPIRVLib)"
}

build_for_arch() {
    local arch="$1"
    local build_dir
    build_dir="$(get_build_dir "$DEP_NAME" "$arch")"

    log_step "=== ${DEP_NAME} ${VERSION} — ${arch} ==="
    export MACOSX_DEPLOYMENT_TARGET="$MESA_MACOSX_DEPLOYMENT_TARGET"
    setup_arch_env "$arch"
    export PKG_CONFIG_PATH="${PKG_CONFIG_PATH}:${MESA_PKG_CONFIG_EXTRA}"

    # KosmicKrisp only, per Mesa's own macOS instructions: no GL, no gallium, no
    # X11 backend, no zstd. vulkan-drivers pins the build to the one driver this
    # project ships. spirv-tools is on because KosmicKrisp's CLC path refuses to
    # configure without it; it resolves to the static copy built into the prefix,
    # never Homebrew's dylib, because pkg-config searches the prefix only.
    meson_setup "$build_dir" "$SRC_DIR" "$arch" \
        -Dplatforms=macos \
        -Dvulkan-drivers=kosmickrisp \
        -Dgallium-drivers= \
        -Dopengl=false \
        -Dllvm=enabled \
        -Dzstd=disabled \
        -Dglx=disabled \
        -Degl=disabled \
        -Dgbm=disabled \
        -Dspirv-tools=enabled \
        -Dbuild-tests=false \
        -Dvalgrind=disabled \
        -Dprefer_static=true

    ninja -C "$build_dir" -j"$JOBS"
    ninja -C "$build_dir" install
}

setup_mesa_llvm
setup_mesa_python
setup_mesa_spirv_translator
clone_at_tag "$SRC_DIR" "$MESA_REPO" "$MESA_TAG" "${DEP_NAME} ${MESA_TAG}"
apply_patches "$DEP_NAME" "$SRC_DIR"

for arch in $ARCHS; do build_for_arch "$arch"; done
