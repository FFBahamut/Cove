#!/usr/bin/env bash
# Builds Cove.app from the Swift package and signs it.
#
#   ./build_app.sh                 # Cove Music alone, for the host architecture
#   ./build_app.sh --with shelf,timer
#                                  # plus the Shelf and Timer mods
#   ./build_app.sh --with all      # every mod in Mods/
#   ./build_app.sh --list          # the mods you can add
#   Tools/add_mod.sh ~/Downloads/Cove-Mod-Shelf.zip
#                                  # put a downloaded mod in Mods/
#   COVE_WITH=shelf ./build_app.sh # same as --with
#   UNIVERSAL=1 ./build_app.sh     # arm64 + x86_64 (requires full Xcode)
#   CONFIG=debug ./build_app.sh    # debug build
#   SIGN_IDENTITY="Apple Development: Me (TEAMID)" ./build_app.sh
#   HARDENED=1 SIGN_IDENTITY="Developer ID Application: …" ./build_app.sh
#                                  # hardened runtime + entitlements + secure
#                                  # timestamp, as notarization needs
#                                  # (Tools/release.sh does this for you)
#   COVE_UPDATE_FEED_URL=https://…/update.json ./build_app.sh
#                                  # turns on "Check for Updates"
#
# Signing: SIGN_IDENTITY if set, else "Cove Local Signing" if it's in the
# keychain (Tools/make_signing_identity.sh creates it), else ad-hoc. Only a
# stable identity keeps the Screen Recording grant across rebuilds.
#
# Output: dist/Cove.app
set -euo pipefail

cd "$(dirname "$0")"

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    GREEN=$'\033[32m'; RED=$'\033[31m'; YELLOW=$'\033[33m'; BOLD=$'\033[1m'; RESET=$'\033[0m'
else
    GREEN=""; RED=""; YELLOW=""; BOLD=""; RESET=""
fi

status_line() {
    local label="$1" text="$2" color="${RESET}"
    case "${label}" in
        PASS) color="${GREEN}" ;;
        FAIL) color="${RED}" ;;
        WARN) color="${YELLOW}" ;;
    esac
    printf "  %s%-6s%s %s\n" "${color}" "${label}" "${RESET}" "${text}"
}

# --- Mods ----------------------------------------------------------------
# A mod is Mods/<Name>/Sources/CoveMod<Name>, the same rule Package.swift
# uses; its lowercase name is what --with takes.
AVAILABLE_MODS=()
for dir in Mods/*/; do
    name="$(basename "${dir}")"
    [[ -d "${dir}Sources/CoveMod${name}" ]] || continue
    AVAILABLE_MODS+=("$(tr '[:upper:]' '[:lower:]' <<<"${name}")")
done
# COVE_WITH works like --with (Tools/release.sh and notarize.sh pass it on).
WITH="${COVE_WITH:-}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --with)
            [[ $# -ge 2 ]] || { echo "error: --with needs a list, e.g. --with shelf,timer" >&2; exit 1; }
            WITH="$2"; shift 2 ;;
        --with=*)
            WITH="${1#--with=}"; shift ;;
        --list)
            if [[ ${#AVAILABLE_MODS[@]} -eq 0 ]]; then
                echo "No mods in Mods/ yet. Download one (Cove-Mod-<Name>.zip) and add it with:"
                echo "  Tools/add_mod.sh ~/Downloads/Cove-Mod-<Name>.zip"
            else
                echo "Mods you can add with --with (comma-separated, or 'all'):"
                for mod in "${AVAILABLE_MODS[@]}"; do echo "  ${mod}"; done
            fi
            exit 0 ;;
        -h|--help)
            awk 'NR > 1 && !/^#/ { exit } NR > 1' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *)
            echo "error: unknown option $1 (try --help)" >&2; exit 1 ;;
    esac
done
MODS=()
WITH="$(tr '[:upper:]' '[:lower:]' <<<"${WITH}" | tr ' ' ',')"
if [[ "${WITH}" == "all" ]]; then
    # ${a[@]+...}: macOS's bash 3.2 calls an empty array unbound under set -u.
    MODS=(${AVAILABLE_MODS[@]+"${AVAILABLE_MODS[@]}"})
elif [[ -n "${WITH}" ]]; then
    IFS=',' read -r -a REQUESTED <<<"${WITH}"
    for mod in ${REQUESTED[@]+"${REQUESTED[@]}"}; do
        [[ -z "${mod}" ]] && continue
        if [[ ! " ${AVAILABLE_MODS[*]:-} " == *" ${mod} "* ]]; then
            echo "error: no mod called '${mod}' in Mods/ (available: ${AVAILABLE_MODS[*]:-none})" >&2
            echo "       Download Cove-Mod-<Name>.zip and run: Tools/add_mod.sh <the zip>" >&2
            exit 1
        fi
        MODS+=("${mod}")
    done
fi
has_mod() { [[ " ${MODS[*]:-} " == *" $1 "* ]]; }
# Package.swift reads this (see the comment at its top).
COVE_MODS="$(IFS=','; echo "${MODS[*]:-}")"
export COVE_MODS
# Each mod selection builds in its own folder (.build-mods/music,
# .build-mods/shelf+timer, ...). main.swift takes a mod in when `canImport`
# finds its module, and SwiftPM keeps every module it has built in one place,
# so a build with fewer mods than an earlier one in the same folder would
# reference mods it doesn't link ("symbol(s) not found").
MOD_KEY="$(printf '%s\n' ${MODS[@]+"${MODS[@]}"} | sort | paste -sd+ -)"
SCRATCH=(--scratch-path ".build-mods/${MOD_KEY:-music}")
# Downloaded mods only go in when asked for; say so, in case that's a surprise.
LEFT_OUT=()
for mod in ${AVAILABLE_MODS[@]+"${AVAILABLE_MODS[@]}"}; do
    has_mod "${mod}" || LEFT_OUT+=("${mod}")
done
if [[ ${#LEFT_OUT[@]} -gt 0 ]]; then
    echo "note: not building in $(IFS=','; echo "${LEFT_OUT[*]}") (add with --with $(IFS=','; echo "${LEFT_OUT[*]}"), or --with all)"
fi

APP_NAME="Cove"
CONFIG="${CONFIG:-release}"
UNIVERSAL="${UNIVERSAL:-0}"
HARDENED="${HARDENED:-0}"
LOCAL_IDENTITY="Cove Local Signing"
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    # Captured first: with pipefail, `security | grep -q` can fail on SIGPIPE.
    IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if grep -q "\"${LOCAL_IDENTITY}\"" <<<"${IDENTITIES}"; then
        SIGN_IDENTITY="${LOCAL_IDENTITY}"
    else
        SIGN_IDENTITY="-"
    fi
fi
DIST_DIR="dist"
APP_DIR="${DIST_DIR}/${APP_NAME}.app"
CONTENTS="${APP_DIR}/Contents"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: build_app.sh must run on macOS" >&2
    exit 1
fi

echo "==> Building ${APP_NAME} (config=${CONFIG}, universal=${UNIVERSAL}, mods=${COVE_MODS:-none}, in ${SCRATCH[1]})"
# SwiftPM caches Package.swift's result without noticing what's in Mods/,
# so a mod added since the last build could be quietly left out.
NO_CACHE=(--manifest-cache none)
if [[ "${UNIVERSAL}" == "1" ]]; then
    swift build "${NO_CACHE[@]}" "${SCRATCH[@]}" -c "${CONFIG}" --arch arm64 --arch x86_64 --product "${APP_NAME}"
    BIN_DIR="$(swift build "${NO_CACHE[@]}" "${SCRATCH[@]}" -c "${CONFIG}" --arch arm64 --arch x86_64 --show-bin-path)"
else
    swift build "${NO_CACHE[@]}" "${SCRATCH[@]}" -c "${CONFIG}" --product "${APP_NAME}"
    BIN_DIR="$(swift build "${NO_CACHE[@]}" "${SCRATCH[@]}" -c "${CONFIG}" --show-bin-path)"
fi
BINARY="${BIN_DIR}/${APP_NAME}"

if [[ ! -x "${BINARY}" ]]; then
    echo "error: executable not found at ${BINARY}" >&2
    exit 1
fi

echo "==> Assembling ${APP_DIR}"
rm -rf "${APP_DIR}"
mkdir -p "${CONTENTS}/MacOS" "${CONTENTS}/Resources"
cp "${BINARY}" "${CONTENTS}/MacOS/${APP_NAME}"
cp "Resources/Info.plist" "${CONTENTS}/Info.plist"
if [[ -f "Resources/AppIcon.icns" ]]; then
  cp "Resources/AppIcon.icns" "${CONTENTS}/Resources/AppIcon.icns"
else
  echo "error: Resources/AppIcon.icns missing (run: python3 Tools/make_icon.py)" >&2
  exit 1
fi
printf 'APPL????' > "${CONTENTS}/PkgInfo"

# Now Playing reader (Helpers/NowPlaying): a small C library that
# /usr/bin/perl loads to read the system's Now Playing, which macOS 15.4+
# won't give Cove itself. Built for both architectures whatever the app's
# build, since perl runs as either. Optional: without it Cove falls back to
# AppleScript (which can't tell which browser tab is playing).
echo "==> Building the Now Playing reader"
READER="${CONTENTS}/Frameworks/libCoveNowPlaying.dylib"
mkdir -p "${CONTENTS}/Frameworks" "${CONTENTS}/Resources/NowPlaying"
build_reader() {
    xcrun clang -dynamiclib -O2 -fblocks -fvisibility=hidden -mmacosx-version-min=14.0 "$@" \
        -install_name @rpath/libCoveNowPlaying.dylib -framework CoreFoundation -lobjc \
        -o "${READER}" Helpers/NowPlaying/cove_now_playing.c
}
if ! build_reader -arch arm64 -arch x86_64; then
    echo "    universal build failed; building for $(uname -m) only"
    if ! build_reader -arch "$(uname -m)"; then
        status_line WARN "Now Playing reader not built; Cove will use AppleScript alone" >&2
        rm -f "${READER}"
    fi
fi
if [[ -f "${READER}" ]]; then
    cp Helpers/NowPlaying/cove-now-playing.pl "${CONTENTS}/Resources/NowPlaying/cove-now-playing.pl"
    status_line PASS "Now Playing reader bundled ($(lipo -archs "${READER}" 2>/dev/null || uname -m))"
else
    rmdir "${CONTENTS}/Frameworks" "${CONTENTS}/Resources/NowPlaying" 2>/dev/null || true
fi
# Privacy strings and entitlements only for the mods that are built in.
ENTITLEMENTS="${DIST_DIR}/Cove.entitlements"
cp "Resources/Cove.entitlements" "${ENTITLEMENTS}"
if has_mod calendar; then
    plutil -insert NSCalendarsFullAccessUsageDescription -string \
        "Cove shows your next meeting in the open island, with a countdown and a join button. Only read on this Mac, only when you turn it on." \
        "${CONTENTS}/Info.plist"
    # PlistBuddy, not plutil: plutil reads the dots in this key as a key path.
    /usr/libexec/PlistBuddy -c "Add :com.apple.security.personal-information.calendars bool true" "${ENTITLEMENTS}"
fi
# Optional: where "Check for Updates" looks (the JSON that Tools/release.sh
# writes). Empty = no update checks at all.
if [[ -n "${COVE_UPDATE_FEED_URL:-}" ]]; then
    if [[ "${COVE_UPDATE_FEED_URL}" != https://* ]]; then
        echo "error: COVE_UPDATE_FEED_URL must be an https:// URL" >&2
        exit 1
    fi
    plutil -replace CoveUpdateFeedURL -string "${COVE_UPDATE_FEED_URL}" "${CONTENTS}/Info.plist"
fi

if [[ "${CONFIG}" == "release" ]]; then
    # Strip local symbols to keep the bundle small (< 8 MB target).
    strip -x "${CONTENTS}/MacOS/${APP_NAME}" 2>/dev/null || true
fi

echo "==> Validating Info.plist"
plutil -lint "${CONTENTS}/Info.plist"

echo "==> Removing extended attributes (quarantine / Finder info)"
xattr -cr "${APP_DIR}"

echo "==> Code signing (identity: ${SIGN_IDENTITY})"
if [[ "${HARDENED}" == "1" ]]; then
    if [[ "${SIGN_IDENTITY}" == "-" || "${SIGN_IDENTITY}" == "${LOCAL_IDENTITY}" ]]; then
        status_line FAIL "HARDENED=1 needs a Developer ID identity (SIGN_IDENTITY=\"Developer ID Application: …\")" >&2
        exit 1
    fi
    if [[ -f "${READER}" ]]; then
        codesign --force --sign "${SIGN_IDENTITY}" --options runtime --timestamp "${READER}"
    fi
    codesign --force --sign "${SIGN_IDENTITY}" --options runtime --timestamp \
        --entitlements "${ENTITLEMENTS}" "${APP_DIR}"
    codesign --verify --deep --strict --verbose=2 "${APP_DIR}"
    SIZE="$(du -sh "${APP_DIR}" | cut -f1)"
    status_line PASS "Built ${APP_DIR} (${SIZE}, hardened runtime, signed: ${SIGN_IDENTITY})"
    exit 0
fi
if [[ "${SIGN_IDENTITY}" != "-" ]] \
    && ! codesign --force --deep --sign "${SIGN_IDENTITY}" --timestamp=none "${APP_DIR}"; then
    status_line WARN "signing with \"${SIGN_IDENTITY}\" failed; falling back to ad-hoc" >&2
    SIGN_IDENTITY="-"
fi
if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    codesign --force --deep --sign - "${APP_DIR}"          # ad-hoc
fi
codesign --verify --deep --strict --verbose=2 "${APP_DIR}"
if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "    note: ad-hoc signed. macOS treats every rebuild as a new app, so the Screen"
    echo "    Recording grant from an earlier build no longer applies (System Settings can"
    echo "    still show Cove switched on). Run ./Tools/make_signing_identity.sh once to fix"
    echo "    that, or use Permissions > Reset Permission in Cove after each rebuild."
fi

SIZE="$(du -sh "${APP_DIR}" | cut -f1)"
status_line PASS "Built ${APP_DIR} (${SIZE}, signed: ${SIGN_IDENTITY})"
echo "    Launch with: open \"${APP_DIR}\""
