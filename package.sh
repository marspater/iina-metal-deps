#!/bin/bash
# Package the build into the drop the app repository consumes:
#
#   drop/lib/*.dylib            every library libmpv reaches, install names at
#                               @rpath, arm64, ad-hoc signed
#   drop/include/               libmpv public headers plus the FFmpeg headers the
#                               app imports
#   drop/vulkan/icd.d/kosmickrisp_mesa_icd.aarch64.json
#   drop/MANIFEST.txt           components, patch hashes and a sha256 per file
#
# Usage: package.sh [arm64]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT_DIR"
source ./versions.env

ARCH="${1:-arm64}"
case "$ARCH" in
    arm64) ;;
    *) echo "Usage: $0 [arm64] — the drop is arm64 only" >&2; exit 1 ;;
esac

INSTALL_DIR="${ROOT_DIR}/install/${ARCH}"
OUTPUT_DIR="${ROOT_DIR}/output/${ARCH}"
DROP_DIR="${ROOT_DIR}/drop"

DRIVER_NAME="libvulkan_kosmickrisp.dylib"
LOADER_NAME="libvulkan.1.dylib"
ICD_NAME="kosmickrisp_mesa_icd.aarch64.json"   # the name the bundling contract uses

# In the app the driver sits in Contents/Frameworks and this manifest in
# Contents/Resources/vulkan/icd.d, and the loader resolves library_path
# relative to the manifest.
ICD_LIBRARY_PATH="../../../Frameworks/${DRIVER_NAME}"

if [ ! -d "${INSTALL_DIR}/lib" ]; then
    echo "ERROR: ${INSTALL_DIR}/lib not found — run build.sh first" >&2
    exit 1
fi

# ── 0. git clones are at their recorded commits ───────────────────────────────
for pin in \
    "libdovi-${LIBDOVI_VERSION} ${LIBDOVI_COMMIT}" \
    "libjxl-${LIBJXL_VERSION} ${LIBJXL_COMMIT}" \
    "libplacebo-${LIBPLACEBO_COMMIT} ${LIBPLACEBO_COMMIT}" \
    "mesa-${MESA_VERSION} ${MESA_COMMIT}" \
    "shaderc-${SHADERC_VERSION} ${SHADERC_COMMIT}" \
    "spirv-headers-${SPIRV_HEADERS_VERSION} ${SPIRV_HEADERS_COMMIT}" \
    "spirv-tools-${SPIRV_TOOLS_VERSION} ${SPIRV_TOOLS_COMMIT}" \
    "vulkan-headers-${VULKAN_HEADERS_VERSION} ${VULKAN_HEADERS_COMMIT}" \
    "vulkan-loader-${VULKAN_LOADER_VERSION} ${VULKAN_LOADER_COMMIT}"; do
    read -r tree commit <<< "$pin"
    head="$(git -C "sources/${tree}" rev-parse HEAD 2>/dev/null)" || head="missing"
    if [ "$head" != "$commit" ]; then
        echo "ERROR: sources/${tree} is at ${head}, versions.env records ${commit}" >&2
        exit 1
    fi
done

# ── 1. libraries: install names and rpaths ────────────────────────────────────
# Walks out from libmpv, copies every library it reaches to output/<arch> and
# rewrites the install names to @rpath. The driver is not on that path (the
# loader opens it by file path), so it is added afterwards.
./fix-install-names.sh "$ARCH"

rm -rf "$DROP_DIR"
mkdir -p "$DROP_DIR/lib" "$DROP_DIR/include" "$DROP_DIR/vulkan/icd.d"

shopt -s nullglob
libs=("$OUTPUT_DIR"/*.dylib)
shopt -u nullglob
if [ ${#libs[@]} -eq 0 ]; then
    echo "ERROR: no dylibs in ${OUTPUT_DIR}" >&2
    exit 1
fi
cp "${libs[@]}" "$DROP_DIR/lib/"

# ── 2. the driver, before the link checks so that it is checked too ─────────────────────────────────────────────────────────────
driver_src="${INSTALL_DIR}/lib/${DRIVER_NAME}"
if [ ! -f "$driver_src" ]; then
    echo "ERROR: ${driver_src} not found — run build-kosmickrisp.sh first" >&2
    exit 1
fi
cp -p "$driver_src" "${DROP_DIR}/lib/${DRIVER_NAME}"
install_name_tool -id "@rpath/${DRIVER_NAME}" "${DROP_DIR}/lib/${DRIVER_NAME}"

# Drop any absolute rpath the Mesa build baked in; nothing outside the bundle
# may be on the driver's search path.
while IFS= read -r rpath; do
    case "$rpath" in
        @*) ;;
        *) install_name_tool -delete_rpath "$rpath" "${DROP_DIR}/lib/${DRIVER_NAME}" 2>/dev/null || true
           echo "  rpath  $rpath  (removed)"
           ;;
    esac
done < <(otool -l "${DROP_DIR}/lib/${DRIVER_NAME}" \
         | awk '/cmd LC_RPATH/{found=1} found && /path /{print $2; found=0}')

# Every @rpath reference in the drop must resolve to a file that is also in the
# drop, and the loader is named by the bundling contract.
for required in "$LOADER_NAME"; do
    [ -f "${DROP_DIR}/lib/${required}" ] || {
        echo "ERROR: ${required} was not reachable from libmpv; is Vulkan enabled in mpv?" >&2
        exit 1
    }
done

shopt -s nullglob
placebo=("${DROP_DIR}"/lib/libplacebo*.dylib)
shopt -u nullglob
if [ ${#placebo[@]} -eq 0 ]; then
    echo "ERROR: libplacebo is not in the drop; is Vulkan enabled in mpv and libplacebo?" >&2
    exit 1
fi

missing=0
for lib in "$DROP_DIR"/lib/*.dylib; do
    while IFS= read -r dep; do
        case "$dep" in
            @rpath/*)
                if [ ! -f "${DROP_DIR}/lib/${dep#@rpath/}" ]; then
                    echo "ERROR: $(basename "$lib") links ${dep}, which is not in the drop" >&2
                    missing=1
                fi
                ;;
            /*|@executable_path/*|@loader_path/*)
                case "$dep" in
                    /usr/lib/*|/System/*) ;;   # system libraries and frameworks
                    *)
                        echo "ERROR: $(basename "$lib") links ${dep}, which is outside the drop" >&2
                        missing=1
                        ;;
                esac
                ;;
        esac
    done < <(otool -L "$lib" | tail -n +2 | awk '{print $1}')
done
[ "$missing" -eq 0 ] || exit 1

# libplacebo versions every entry point (_pl_log_create_418). A library built against another API
# version loads, then crashes at its first call, so every _pl_* import must be an export of the
# libplacebo in the drop.
placebo_exports="$(nm -gU "${placebo[0]}" | awk '/ _pl_/{print $3}' | sort -u)"
for lib in "$DROP_DIR"/lib/*.dylib; do
    unresolved="$(comm -23 <(nm -u "$lib" | awk '/^_pl_/{print $1}' | sort -u) <(printf '%s\n' "$placebo_exports"))"
    if [ -n "$unresolved" ]; then
        echo "ERROR: $(basename "$lib") imports _pl_ symbols that $(basename "${placebo[0]}") does not export:" >&2
        printf '%s\n' "$unresolved" | head -5 | sed 's/^/  /' >&2
        missing=1
    fi
done
[ "$missing" -eq 0 ] || exit 1

# ── 3. headers ────────────────────────────────────────────────────────────────
./copy-headers.sh "${INSTALL_DIR}/include" "${DROP_DIR}/include"

# ── 4. ICD manifest ───────────────────────────────────────────────────────────
icd_src="${INSTALL_DIR}/share/vulkan/icd.d/${ICD_NAME}"
mkdir -p "${DROP_DIR}/vulkan/icd.d"
python3 - "$icd_src" "${DROP_DIR}/vulkan/icd.d/${ICD_NAME}" "$ICD_LIBRARY_PATH" "$VULKAN_LOADER_VERSION" <<'PY'
import json, os, sys

src, dest, library_path, api_version = sys.argv[1:5]
manifest = None
if os.path.exists(src):
    with open(src) as f:
        manifest = json.load(f)
if manifest is None:
    manifest = {
        "ICD": {"api_version": api_version, "library_path": library_path},
        "file_format_version": "1.0.1",
    }
manifest.setdefault("file_format_version", "1.0.1")
manifest["ICD"]["library_path"] = library_path
with open(dest, "w") as f:
    json.dump(manifest, f, indent=4)
    f.write("\n")
PY
echo "ICD manifest: ${DROP_DIR}/vulkan/icd.d/${ICD_NAME}"

# ── 5. signing — before hashing, since signing rewrites the binaries ──────────
for lib in "$DROP_DIR"/lib/*.dylib; do
    codesign --force --sign - --timestamp=none "$lib"
done

# ── 6. arch check: the drop is arm64 and nothing else ─────────────────────────
for lib in "$DROP_DIR"/lib/*.dylib; do
    archs="$(lipo -archs "$lib")"
    if [ "$archs" != "arm64" ]; then
        echo "ERROR: $(basename "$lib") is ${archs}, expected arm64" >&2
        exit 1
    fi
done

# ── 7. MANIFEST.txt ───────────────────────────────────────────────────────────
manifest="${DROP_DIR}/MANIFEST.txt"
{
    echo "IINA Metal dependency drop"
    echo "built: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "host: $(uname -m), macOS $(sw_vers -productVersion), $(xcodebuild -version 2>/dev/null | head -n 1)"
    echo "arch: ${ARCH}"

    echo
    echo "[components]"
    echo "# name<TAB>version"
    python3 - versions.env <<'PY'
import re, sys

entries = {}
for line in open(sys.argv[1]):
    m = re.match(r'^([A-Z0-9_]+)_(VERSION|COMMIT)="?([^"\n]*)"?\s*$', line)
    if not m:
        continue
    name, kind, value = m.groups()
    entries.setdefault(name, {})[kind] = value

for name in sorted(entries):
    kinds = entries[name]
    if 'VERSION' in kinds and 'COMMIT' in kinds:
        print(f"{name}\t{kinds['VERSION']} ({kinds['COMMIT']})")
    elif 'VERSION' in kinds:
        print(f"{name}\t{kinds['VERSION']}")
    else:
        print(f"{name}\t{kinds['COMMIT']}")
PY

    echo
    echo "[patches]"
    echo "# file<TAB>sha256"
    shopt -s nullglob
    for dir in patches/*/; do
        files=("$dir"*.patch)
        if [ ${#files[@]} -eq 0 ]; then
            printf '%s\tnone\n' "${dir#./}"
        else
            for p in "${files[@]}"; do
                printf '%s\t%s\n' "${p#./}" "$(shasum -a 256 "$p" | awk '{print $1}')"
            done
        fi
    done
    shopt -u nullglob

    echo
    echo "[files]"
    echo "# sha256<TAB>bytes<TAB>path"
    find "$DROP_DIR" -type f ! -name MANIFEST.txt | sort | while IFS= read -r f; do
        rel="${f#${DROP_DIR}/}"
        printf '%s\t%s\t%s\n' "$(shasum -a 256 "$f" | awk '{print $1}')" "$(stat -f%z "$f")" "$rel"
    done
} > "$manifest"

# ── 8. summary ────────────────────────────────────────────────────────────────
echo
echo "Drop: ${DROP_DIR}"
du -sh "$DROP_DIR"
echo "libraries: $(find "$DROP_DIR/lib" -name '*.dylib' | wc -l | tr -d ' ')"
echo "driver:    $(du -h "$DROP_DIR/lib/${DRIVER_NAME}" | cut -f1)"
echo "manifest:  ${manifest}"
