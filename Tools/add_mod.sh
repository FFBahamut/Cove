#!/usr/bin/env bash
# Puts downloaded mods into Mods/ so build_app.sh can build them in.
#
#   Tools/add_mod.sh ~/Downloads/Cove-Mod-Shelf.zip
#   Tools/add_mod.sh ~/Downloads/Cove-Mod-Shelf.zip ~/Downloads/Cove-Mod-Timer.zip
#   Tools/add_mod.sh ~/Downloads/Shelf        # an unzipped mod folder works too
#
# A mod that's already there is replaced by the new copy. Then:
#
#   ./build_app.sh --with shelf,timer
#
# Get mods from the same release as your Cove Music: a mod from another
# version may not build against it.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -eq 0 ]]; then
    awk 'NR > 1 && !/^#/ { exit } NR > 1' "$0" | sed 's/^# \{0,1\}//'
    exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/cove-mod.XXXXXX")"
LOCK="Mods/.add_mod.lock"
HAVE_LOCK=0
trap 'rm -rf "${WORK}"; if [[ ${HAVE_LOCK} -eq 1 ]]; then rm -rf "${LOCK}"; fi' EXIT
ADDED=()

# Only one add_mod.sh swaps folders in Mods/ at a time. mkdir is atomic; a
# lock left by a run that was killed is taken over.
take_lock() {
    mkdir -p Mods
    until mkdir "${LOCK}" 2>/dev/null; do
        local owner
        owner="$(cat "${LOCK}/pid" 2>/dev/null || true)"
        if [[ -n "${owner}" ]] && ! kill -0 "${owner}" 2>/dev/null; then
            rm -rf "${LOCK}"
            continue
        fi
        sleep 0.1
    done
    echo $$ > "${LOCK}/pid"
    HAVE_LOCK=1
}

drop_lock() {
    rm -rf "${LOCK}"
    HAVE_LOCK=0
}

# A mod folder is <Name>/Sources/CoveMod<Name>.
is_mod() { [[ -d "$1/Sources/CoveMod$(basename "$1")" ]]; }

# Every mod folder under $1 (however deep the zip nests it).
find_mods() {
    find "$1" -type d -path '*/Sources/CoveMod*' -prune 2>/dev/null | while read -r sources; do
        local mod
        mod="$(dirname "$(dirname "${sources}")")"
        # CoveMod<Name>Core matches the pattern too; only the mod's own counts.
        if [[ "$(basename "${sources}")" == "CoveMod$(basename "${mod}")" ]]; then
            echo "${mod}"
        fi
    done | sort -u
}

install_mod() {
    local from="$1" name
    name="$(basename "${from}")"
    # Copy first, then swap it in under the lock: another add_mod.sh running
    # at the same time can't copy into a half-made folder.
    local staged="${WORK}/staged-${name}"
    rm -rf "${staged}"
    cp -R "${from}" "${staged}"
    take_lock
    rm -rf "Mods/${name}"
    mv "${staged}" "Mods/${name}"
    drop_lock
    ADDED+=("$(tr '[:upper:]' '[:lower:]' <<<"${name}")")
    echo "added ${name} -> Mods/${name}"
}

for item in "$@"; do
    if [[ -f "${item}" ]]; then
        unpacked="${WORK}/$(basename "${item}").d"
        mkdir -p "${unpacked}"
        if ! unzip -q "${item}" -d "${unpacked}" 2>/dev/null; then
            echo "error: ${item} isn't a zip" >&2
            exit 1
        fi
        mods="$(find_mods "${unpacked}")"
    elif [[ -d "${item}" ]]; then
        if is_mod "${item%/}"; then mods="${item%/}"; else mods="$(find_mods "${item}")"; fi
    else
        echo "error: no such file or folder: ${item}" >&2
        exit 1
    fi
    if [[ -z "${mods}" ]]; then
        echo "error: no mod in ${item} (looking for <Name>/Sources/CoveMod<Name>)" >&2
        exit 1
    fi
    while read -r mod; do
        install_mod "${mod}"
    done <<<"${mods}"
done

echo
echo "Build it in with:  ./build_app.sh --with $(IFS=','; echo "${ADDED[*]}")"
