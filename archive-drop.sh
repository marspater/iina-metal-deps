#!/bin/bash
# Packs drop/ into the one archive the app's CI downloads (app/docs/CI.md), hashes it and prints the
# commands that publish it. It uploads nothing and sets nothing.
#
# Usage: archive-drop.sh [drop-dir [out-dir]]
#   Defaults: drop-dir = drop   out-dir = output
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
drop="${1:-${ROOT_DIR}/drop}"
out_dir="${2:-${ROOT_DIR}/output}"

if [ "$(basename "$drop")" != "drop" ] || [ ! -f "$drop/MANIFEST.txt" ] ||
    [ ! -d "$drop/lib" ] || [ ! -d "$drop/vulkan" ]; then
    echo "ERROR: ${drop} is not a packaged drop/ (run package.sh first)" >&2
    exit 1
fi

# What gets published has to be what package.sh wrote and hashed.
(cd "$drop" && awk -F '\t' '/^\[files\]/ { files = 1; next } files && !/^#/ { print $1 "  " $3 }' MANIFEST.txt |
    shasum -a 256 -c - > /dev/null) || {
    echo "ERROR: ${drop} no longer matches its MANIFEST.txt; run package.sh again" >&2
    exit 1
}

stamp="$(sed -n 's/^built: \(.*\)Z$/\1/p' "$drop/MANIFEST.txt" | tr -d ':-' | tr 'T' '-')"
tag="drop-${stamp}"
name="iina-metal-${tag}.tar.gz"
mkdir -p "$out_dir"
COPYFILE_DISABLE=1 tar -czf "${out_dir}/${name}" --exclude .DS_Store -C "$(dirname "$drop")" drop
sha="$(shasum -a 256 "${out_dir}/${name}" | awk '{print $1}')"

cat <<EOF
archive: ${out_dir}/${name}
sha256:  ${sha}

To publish it, and turn on the app's build jobs:

gh release create ${tag} "${out_dir}/${name}" -R marspater/iina-metal-deps \\
  --title "Dependency drop ${stamp}" --notes "sha256 ${sha}"
gh variable set IINA_METAL_DEPS_URL -R marspater/iina-metal \\
  --body "https://github.com/marspater/iina-metal-deps/releases/download/${tag}/${name}"
gh variable set IINA_METAL_DEPS_SHA256 -R marspater/iina-metal --body "${sha}"
EOF
