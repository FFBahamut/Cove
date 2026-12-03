#!/usr/bin/env bash
# Makes the downloads: Cove Music on its own, and one zip per mod.
#
#   Tools/package_downloads.sh            # -> dist/downloads/
#   Tools/package_downloads.sh some/dir   # somewhere else
#
#   Cove-Music.zip        the app's source with an empty Mods/ (just its
#                         README), ready for ./build_app.sh
#   Cove-Mod-<Name>.zip   Cove/Mods/<Name>/, nothing else
#
# Both start with a Cove/ folder, so unzipping them in the same place puts
# a mod straight into Cove/Mods/ (or use Tools/add_mod.sh from anywhere).
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
OUT="${1:-dist/downloads}"
mkdir -p "${OUT}"
OUT="$(cd "${OUT}" && pwd)"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/cove-downloads.XXXXXX")"
trap 'rm -rf "${STAGE}"' EXIT

# Source only: no git history, build products or local logs.
copy_source() {
    local from="$1" to="$2"
    mkdir -p "${to}"
    (cd "${from}" && find . \
        \( -name .git -o -name .build -o -name '.build-*' -o -name dist -o -name .verify-logs \
           -o -name .swiftpm -o -name .DS_Store \) -prune -o -type f -print) |
    while read -r file; do
        mkdir -p "${to}/$(dirname "${file}")"
        cp -p "${from}/${file}" "${to}/${file}"
    done
}

# make_zip <zip name> <folder holding Cove/>
make_zip() {
    local name="$1" from="$2"
    rm -f "${OUT}/${name}"
    (cd "${from}" && zip -qrX "${OUT}/${name}" Cove)
    echo "  ${name}  ($(unzip -Z1 "${OUT}/${name}" | grep -vc '/$') files)"
}

echo "==> ${OUT}"

# Cove Music: everything except the mods themselves.
copy_source "${ROOT}" "${STAGE}/music/Cove"
for dir in "${STAGE}/music/Cove/Mods"/*/; do
    [[ -d "${dir}" ]] && rm -rf "${dir}"
done
chmod +x "${STAGE}/music/Cove/"*.sh "${STAGE}/music/Cove/Tools/"*.sh
make_zip Cove-Music.zip "${STAGE}/music"

# One per mod.
for dir in "${ROOT}/Mods"/*/; do
    [[ -d "${dir}" ]] || continue
    name="$(basename "${dir}")"
    [[ -d "${dir}Sources/CoveMod${name}" ]] || continue
    copy_source "${dir%/}" "${STAGE}/mod-${name}/Cove/Mods/${name}"
    make_zip "Cove-Mod-${name}.zip" "${STAGE}/mod-${name}"
done
