#!/usr/bin/env bash
# Install / remove / overlap tests for Cove's mods.
#
#   Tests/ModInstall/mod_install_test.sh            # everything
#   QUICK=1 Tests/ModInstall/mod_install_test.sh    # skip the swift manifest checks
#
# Mods are folders in Mods/ that Package.swift compiles in when asked for
# (see Mods/README.md). This works on a throwaway copy: it makes the
# downloads with Tools/package_downloads.sh, unzips Cove Music into a temp
# folder, and installs/removes the mod zips there with Tools/add_mod.sh.
# Nothing outside that temp folder is touched; it's deleted at the end.
#
# "Relaunch" here means reading Package.swift afresh
# (--manifest-cache none): the set of mods the next build would contain.
# Every line is PASS or FAIL; the exit status is the number of FAILs.
set -uo pipefail
cd "$(dirname "$0")/../.."
REPO="$(pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/cove-modtest.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT
FAILS=0
PASSES=0
pass() { PASSES=$((PASSES + 1)); echo "PASS  $1"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL  $1"; [[ -n "${2:-}" ]] && echo "      ${2}"; }
check() { local name="$1"; shift; if "$@"; then pass "${name}"; else fail "${name}" "${DETAIL:-}"; fi; DETAIL=""; }
DETAIL=""

bash Tools/package_downloads.sh "${WORK}/dl" >/dev/null || { echo "FAIL  package_downloads.sh"; exit 1; }
MODS=(Alerts Calendar Monitor Shelf Timer)
fresh() {
    rm -rf "${WORK}/t"
    mkdir -p "${WORK}/t"
    (cd "${WORK}/t" && unzip -q "${WORK}/dl/Cove-Music.zip")
    T="${WORK}/t/Cove"
}
zipfor() { echo "${WORK}/dl/Cove-Mod-$1.zip"; }
install() { "${T}/Tools/add_mod.sh" "$@" >/dev/null 2>&1; }
remove() { rm -rf "${T}/Mods/$1"; }

# The set of mods build_app.sh sees, sorted, comma-separated.
# (Only the lines under "Mods you can add"; with none, the hint isn't a mod.)
listed() { (cd "${T}" && ./build_app.sh --list 2>/dev/null | sed -n '/^Mods you can add/,$ s/^  //p' | sort | paste -sd, -); }
# The set the next build would compile (fresh Package.swift read).
compiled() {
    (cd "${T}" && COVE_MODS=all swift package --manifest-cache none dump-package 2>/dev/null) |
        python3 -c "import json,sys,re; d=json.load(sys.stdin); print(','.join(sorted(m.group(1).lower() for t in d['targets'] for m in [re.fullmatch(r'CoveMod([A-Za-z]+)', t['name'])] if m and not t['name'].endswith(('Core','Tests')))))"
}
expect() { echo "$@" | tr ' ' '\n' | sed '/^$/d' | tr '[:upper:]' '[:lower:]' | sort | paste -sd, -; }
# Every installed mod is byte-for-byte the one in its zip.
intact() {
    local name ref
    for name in "$@"; do
        ref="${WORK}/ref/${name}"
        if [[ ! -d "${ref}" ]]; then
            mkdir -p "${WORK}/ref"
            (cd "${WORK}/ref" && unzip -q "$(zipfor "${name}")" && mv "Cove/Mods/${name}" "${ref}" && rm -rf Cove)
        fi
        if ! diff -r "${ref}" "${T}/Mods/${name}" >/dev/null 2>&1; then
            DETAIL="Mods/${name} differs from its zip: $(diff -rq "${ref}" "${T}/Mods/${name}" 2>&1 | head -3 | tr '\n' ' ')"
            return 1
        fi
    done
}
same() { if [[ "$1" == "$2" ]]; then return 0; fi; DETAIL="expected '$2', got '$1'"; return 1; }
manifest_ok() {
    [[ -n "${QUICK:-}" ]] && return 0
    local got
    got="$(compiled)"
    same "${got}" "$1"
}

echo "== 1. One at a time"
for mod in "${MODS[@]}"; do
    fresh
    install "$(zipfor "${mod}")"
    want="$(expect "${mod}")"
    check "install ${mod} alone: listed"   same "$(listed)" "${want}"
    check "install ${mod} alone: intact"   intact "${mod}"
    check "install ${mod} alone: compiled" manifest_ok "${want}"
    remove "${mod}"
    check "remove ${mod}: nothing left"    same "$(listed)" ""
    check "remove ${mod}: compiled"        manifest_ok ""
done

echo "== 2. All together, then removed in a shuffled order"
fresh
install $(for m in "${MODS[@]}"; do zipfor "${m}"; done)
check "install all five: listed" same "$(listed)" "$(expect "${MODS[@]}")"
check "install all five: intact" intact "${MODS[@]}"
check "install all five: compiled" manifest_ok "$(expect "${MODS[@]}")"
left=("${MODS[@]}")
for mod in Timer Alerts Shelf Calendar Monitor; do
    remove "${mod}"
    left=($(for m in "${left[@]}"; do [[ "${m}" != "${mod}" ]] && echo "${m}"; done))
    check "remove ${mod} from the rest: listed" same "$(listed)" "$(expect "${left[@]:-}")"
done
check "all removed: compiled" manifest_ok ""

echo "== 3. Every subset (pairs, triples, ... all 32), fresh read each time"
for mask in $(seq 0 31); do
    fresh
    chosen=()
    for i in 0 1 2 3 4; do (( mask & (1 << i) )) && chosen+=("${MODS[$i]}"); done
    [[ ${#chosen[@]} -gt 0 ]] && install $(for m in "${chosen[@]}"; do zipfor "${m}"; done)
    want="$(expect "${chosen[@]:-}")"
    check "subset {${want}}: listed" same "$(listed)" "${want}"
    check "subset {${want}}: compiled" manifest_ok "${want}"
done

echo "== 4. 200 random install/remove rounds"
fresh
seed=4242
rand() { seed=$(( (seed * 1103515245 + 12345) % 2147483648 )); echo $(( seed % $1 )); }
declare -A have=()
bad=0
for round in $(seq 1 200); do
    mod="${MODS[$(rand 5)]}"
    if [[ -n "${have[${mod}]:-}" && $(rand 2) -eq 0 ]]; then
        remove "${mod}"; unset "have[${mod}]"
    else
        # Sometimes several at once, sometimes a duplicate install.
        extra="${MODS[$(rand 5)]}"
        install "$(zipfor "${mod}")" "$(zipfor "${extra}")"
        have[${mod}]=1; have[${extra}]=1
    fi
    want="$(expect "${!have[@]}")"
    got="$(listed)"
    if [[ "${got}" != "${want}" ]]; then bad=$((bad + 1)); [[ ${bad} -le 3 ]] && echo "      round ${round}: expected '${want}', got '${got}'"; fi
    if [[ $((round % 25)) -eq 0 ]]; then
        if ! intact "${!have[@]}"; then bad=$((bad + 1)); echo "      round ${round}: ${DETAIL}"; DETAIL=""; fi
        if [[ -z "${QUICK:-}" ]]; then
            got="$(compiled)"
            if [[ "${got}" != "${want}" ]]; then bad=$((bad + 1)); echo "      round ${round} compiled: expected '${want}', got '${got}'"; fi
        fi
    fi
done
check "200 random rounds: set always right, mods intact" test "${bad}" -eq 0

echo "== 5. At the same time"
# Five different mods installed at once.
fresh
for mod in "${MODS[@]}"; do install "$(zipfor "${mod}")" & done
wait
check "5 different installs at once: listed" same "$(listed)" "$(expect "${MODS[@]}")"
check "5 different installs at once: intact" intact "${MODS[@]}"

# The same mod installed five times at once.
same_bad=0
for attempt in $(seq 1 20); do
    fresh
    for _ in 1 2 3 4 5; do install "$(zipfor Shelf)" & done
    wait
    if [[ "$(listed)" != "shelf" ]] || ! intact Shelf; then
        same_bad=$((same_bad + 1))
        [[ ${same_bad} -le 2 ]] && echo "      attempt ${attempt}: listed '$(listed)'; ${DETAIL}; nested: $(find "${T}/Mods/Shelf" -maxdepth 1 -name Shelf 2>/dev/null | head -1)"
        DETAIL=""
    fi
done
check "same mod installed 5x at once (20 tries): one intact copy" test "${same_bad}" -eq 0

# Removals started while installs are still running.
race_bad=0
for attempt in $(seq 1 20); do
    fresh
    install "$(zipfor Timer)" &
    install "$(zipfor Monitor)" &
    sleep 0.0$((attempt % 10))
    remove Timer &
    remove Monitor &
    wait
    for mod in Timer Monitor; do
        if [[ -e "${T}/Mods/${mod}" ]] && ! intact "${mod}"; then
            race_bad=$((race_bad + 1))
            [[ ${race_bad} -le 2 ]] && echo "      attempt ${attempt}: half-installed ${mod}: ${DETAIL}"
            DETAIL=""
        fi
    done
done
check "remove during install (20 tries): never half a mod" test "${race_bad}" -eq 0

echo "== 6. Bad input"
fresh
install "$(zipfor Shelf)"
before="$(cd "${T}" && find Mods -type f | sort | md5sum)"
printf 'not a zip' > "${WORK}/corrupt.zip"
check "corrupt zip: rejected" bash -c "! '${T}/Tools/add_mod.sh' '${WORK}/corrupt.zip' >/dev/null 2>&1"
head -c 3000 "$(zipfor Timer)" > "${WORK}/truncated.zip"
check "truncated zip: rejected" bash -c "! '${T}/Tools/add_mod.sh' '${WORK}/truncated.zip' >/dev/null 2>&1"
mkdir -p "${WORK}/hollow/Cove/Mods/Hollow/Sources" && (cd "${WORK}/hollow" && zip -qr "${WORK}/hollow.zip" Cove)
check "mod without its Sources/CoveMod<Name>: rejected" bash -c "! '${T}/Tools/add_mod.sh' '${WORK}/hollow.zip' >/dev/null 2>&1"
check "missing file: rejected" bash -c "! '${T}/Tools/add_mod.sh' '${WORK}/nope.zip' >/dev/null 2>&1"
check "bad input left Mods/ untouched" same "$(cd "${T}" && find Mods -type f | sort | md5sum)" "${before}"
install "$(zipfor Shelf)"
install "$(zipfor Shelf)"
check "duplicate install: one copy" same "$(listed)" "shelf"
check "duplicate install: intact" intact Shelf

# A folder with the same name in another case. On macOS's usual
# case-insensitive disk this is the same folder; on a case-sensitive one
# build_app.sh would see two.
if mkdir "${T}/Mods/shelf" 2>/dev/null; then
    cp -R "${T}/Mods/Shelf/." "${T}/Mods/shelf/"
    check "same name, other case: listed once" same "$(listed)" "shelf"
    check "same name, other case: compiled once" manifest_ok "shelf"
    rm -rf "${T}/Mods/shelf"
else
    pass "same name, other case: the disk is case-insensitive, so it's one folder"
fi

echo
echo "${PASSES} passed, ${FAILS} failed"
exit "${FAILS}"
