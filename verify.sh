#!/usr/bin/env bash
# End-to-end verification for Cove (run on macOS 14+ with Xcode or the
# Command Line Tools installed). Every step runs even if an earlier one fails;
# a pass/fail summary is printed at the end and the exit code is non-zero if
# anything failed.
#
#   ./verify.sh              # standard run
#   SANITIZE=1 ./verify.sh   # + ThreadSanitizer and AddressSanitizer test runs
#
# It builds Cove Music alone and with every mod (both must compile), runs
# every test (base and mods), then checks the music-only app bundle.
set -uo pipefail

cd "$(dirname "$0")"

APP="dist/Cove.app"
BIN="${APP}/Contents/MacOS/Cove"
PLIST="${APP}/Contents/Info.plist"
LOG_DIR=".verify-logs"
mkdir -p "${LOG_DIR}"

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    GREEN=$'\033[32m'; RED=$'\033[31m'; YELLOW=$'\033[33m'; BOLD=$'\033[1m'; RESET=$'\033[0m'
else
    GREEN=""; RED=""; YELLOW=""; BOLD=""; RESET=""
fi

declare -a NAMES=()
declare -a RESULTS=()
FAILURES=0

record() {   # record <name> <status: PASS|FAIL|SKIP> [detail]
    NAMES+=("$1")
    RESULTS+=("$2${3:+ - $3}")
    [[ "$2" == "FAIL" ]] && FAILURES=$((FAILURES + 1))
    return 0
}

print_failure_details() { # print_failure_details <logfile> [display-path]
    local logfile="$1"
    local label="${2:-${logfile}}"
    local matches
    matches="$(LC_ALL=C grep -anE -C 2 "✘|Issue recorded|recorded an issue|error:|failed after" "${logfile}" 2>/dev/null | head -n 80 || true)"
    if [[ -n "${matches}" ]]; then
        echo "    ${RED}Matching failure lines in ${label}:${RESET}"
        printf '%s\n' "${matches}" | sed 's/^/      /'
    fi
}

run_step() { # run_step <name> <logfile> <command...>
    local name="$1" log="$2"
    shift 2
    echo "${BOLD}==> ${name}${RESET}"
    "$@" >"${LOG_DIR}/${log}" 2>&1 &
    local pid=$! start=$SECONDS progress
    if [[ -t 1 ]]; then
        # Show elapsed time and the build counter so a long step doesn't look frozen.
        while kill -0 "$pid" 2>/dev/null; do
            progress=$(grep -oE '\[ ?[0-9]+ ?/ ?[0-9]+ ?\]' "${LOG_DIR}/${log}" 2>/dev/null | tail -n 1)
            printf '\r    working... %ds %s   ' $((SECONDS - start)) "${progress}"
            sleep 1
        done
        printf '\r\033[K'
    fi
    if wait "$pid"; then
        echo "    ${GREEN}PASS${RESET}"
        record "${name}" PASS
    else
        case "${log}" in
            test.log|tsan.log|asan.log)
                print_failure_details "${LOG_DIR}/${log}" "${LOG_DIR}/${log}"
                ;;
        esac
        echo "    ${RED}FAIL${RESET} (last lines of ${LOG_DIR}/${log}):"
        tail -n 25 "${LOG_DIR}/${log}" | sed 's/^/      /'
        record "${name}" FAIL "see ${LOG_DIR}/${log}"
    fi
}

# --- 0. Environment ---------------------------------------------------------
if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "${RED}verify.sh must run on macOS.${RESET}" >&2
    exit 2
fi
echo "${BOLD}Cove verification${RESET} - $(sw_vers -productName) $(sw_vers -productVersion), $(uname -m)"
swift --version 2>&1 | head -n 1
echo

# The macOS 27 SDK turned @State into a macro whose plugin only ships with
# Xcode, so the Command Line Tools can't build it. Views store State by hand.
if grep -rnE '^[[:space:]]*@State([[:space:](]|$)' Sources Mods >/dev/null; then
    echo "${RED}@State found - use State(initialValue:) storage instead:${RESET}"
    grep -rnE '^[[:space:]]*@State([[:space:](]|$)' Sources Mods | sed 's/^/    /'
    record "no @State macro" FAIL
else
    record "no @State macro" PASS
fi

# --- 1. Strict-concurrency builds --------------------------------------------
# Package.swift looks at Mods/, which SwiftPM's manifest cache doesn't
# notice; don't let a stale cache leave a mod out.
NO_CACHE=(--manifest-cache none)
# Cove Music alone builds in its own folder, the one build_app.sh uses for it:
# in .build, modules left by the all-mods builds of an earlier run would make
# main.swift's `canImport` take mods in that this build doesn't link.
run_step "swift build, Cove Music (strict concurrency = complete)" build.log \
    swift build "${NO_CACHE[@]}" --scratch-path .build-mods/music -Xswiftc -strict-concurrency=complete
run_step "swift build, every mod (COVE_MODS=all)" build-mods.log \
    env COVE_MODS=all swift build "${NO_CACHE[@]}" -Xswiftc -strict-concurrency=complete

# Surface any concurrency diagnostics even if the builds succeeded.
if cat "${LOG_DIR}/build.log" "${LOG_DIR}/build-mods.log" \
    | grep -Eiq "warning:.*(sendable|actor-isolated|data race|concurrency)"; then
    record "no concurrency warnings" FAIL "see ${LOG_DIR}/build*.log"
    echo "    ${YELLOW}concurrency warnings present${RESET}"
else
    record "no concurrency warnings" PASS
fi

# --- 2. Tests with coverage --------------------------------------------------
# Enforce strict CPU/memory/timing perf assertions on local runs while letting
# shared CI runners scale or skip host-contention checks unless opted in.
if [[ -z "${GITHUB_ACTIONS:-}" ]]; then
    export COVE_PERF_TESTS="${COVE_PERF_TESTS:-1}"
fi
# The tests use Swift Testing, which (unlike XCTest) ships with the Command
# Line Tools. Tools/test.sh is `swift test` plus, with the Command Line Tools,
# the path to Swift Testing's macros, which Swift 6.4 there doesn't always find.
run_step "swift test, base + mods (--enable-code-coverage)" test.log \
    env COVE_MODS=all ./Tools/test.sh "${NO_CACHE[@]}" --enable-code-coverage

# Swift 6.4 runs each test target on its own, so there may be several
# summary lines: show them all.
grep -aE "Test run with [0-9]+ tests? (in [0-9]+ suites? )?(passed|failed)" "${LOG_DIR}/test.log" \
    | sed 's/^[^T]*/    /' || true

COV_JSON="$(COVE_MODS=all ./Tools/test.sh "${NO_CACHE[@]}" --show-codecov-path 2>/dev/null || true)"
if [[ -n "${COV_JSON}" && -f "${COV_JSON}" ]]; then
    COVERAGE="$(/usr/bin/python3 - "${COV_JSON}" <<'PY' 2>/dev/null || true
import json, sys
data = json.load(open(sys.argv[1]))
covered = total = 0
for f in data["data"][0]["files"]:
    name = f["filename"]
    if "/Sources/CoveCore/" in name:
        lines = f["summary"]["lines"]
        covered += lines["covered"]
        total += lines["count"]
print(f"{(100.0 * covered / total) if total else 0:.1f}")
PY
)"
    if [[ -n "${COVERAGE}" ]]; then
        echo "    CoveCore line coverage: ${COVERAGE}%"
        record "coverage report" PASS "CoveCore lines ${COVERAGE}%"
    else
        record "coverage report" SKIP "could not parse ${COV_JSON}"
    fi
else
    record "coverage report" SKIP "no coverage JSON produced"
fi

# --- 2b. Sanitizers (opt-in: SANITIZE=1) -------------------------------------
if [[ "${SANITIZE:-0}" == "1" ]]; then
    echo "${BOLD}==> ThreadSanitizer / AddressSanitizer${RESET}"
    run_step "swift test --sanitize=thread" tsan.log \
        env COVE_MODS=all ./Tools/test.sh "${NO_CACHE[@]}" --sanitize=thread --scratch-path .build-tsan
    run_step "swift test --sanitize=address" asan.log \
        env COVE_MODS=all ./Tools/test.sh "${NO_CACHE[@]}" --sanitize=address --scratch-path .build-asan
else
    record "sanitizer runs" SKIP "set SANITIZE=1 to run TSan + ASan"
fi

# --- 3. App bundle -----------------------------------------------------------
run_step "build_app.sh (Cove Music, release .app, signed)" bundle.log ./build_app.sh

# --- 4. Mach-O checks --------------------------------------------------------
echo "${BOLD}==> Mach-O binary${RESET}"
if [[ -f "${BIN}" ]]; then
    FILE_INFO="$(file "${BIN}")"
    echo "    ${FILE_INFO#*: }"
    if [[ "${FILE_INFO}" == *"Mach-O"* && "${FILE_INFO}" == *"executable"* ]]; then
        record "Mach-O executable" PASS "$(lipo -archs "${BIN}" 2>/dev/null || uname -m)"
    else
        record "Mach-O executable" FAIL "${FILE_INFO#*: }"
    fi
    MINOS="$(otool -l "${BIN}" | awk '/LC_BUILD_VERSION/{f=1} f&&/minos/{print $2; exit}')"
    if [[ -n "${MINOS}" && "${MINOS%%.*}" -ge 14 ]]; then
        record "deployment target >= 14.0" PASS "minos ${MINOS}"
    else
        record "deployment target >= 14.0" FAIL "minos '${MINOS:-unknown}'"
    fi
    if otool -L "${BIN}" | grep -q "ScreenCaptureKit.framework"; then
        record "links ScreenCaptureKit" PASS
    else
        record "links ScreenCaptureKit" FAIL
    fi
    for framework in Metal MetalKit CoreAudio IOKit; do
        if otool -L "${BIN}" | grep -q "${framework}.framework"; then
            record "links ${framework}" PASS
        else
            record "links ${framework}" FAIL
        fi
    done
    BUNDLE_KB="$(du -sk "${APP}" | cut -f1)"
    if [[ "${BUNDLE_KB}" -lt 8192 ]]; then
        record "bundle < 8 MB" PASS "$((BUNDLE_KB / 1024)).$(( (BUNDLE_KB % 1024) * 10 / 1024 )) MB"
    else
        record "bundle < 8 MB" FAIL "${BUNDLE_KB} KB"
    fi
else
    echo "    ${RED}missing ${BIN}${RESET}"
    record "Mach-O executable" FAIL "binary not found"
fi

# --- 4b. GPU self-test ---------------------------------------------------------
# Compiles the runtime Metal shaders on this Mac, builds both pipelines and
# renders every visualizer style offscreen (no window, no permissions).
if [[ -x "${BIN}" ]]; then
    run_step "Metal self-test (shaders + offscreen render)" selftest.log "${BIN}" --self-test
    sed 's/^/    /' "${LOG_DIR}/selftest.log"
else
    record "Metal self-test (shaders + offscreen render)" FAIL "binary not found"
fi

# --- 4c. Now Playing reader ---------------------------------------------------
# Loads the bundled reader into /usr/bin/perl with its input already closed:
# it must announce itself ("ready") and exit cleanly. Needs no permissions.
# Built for both architectures so perl can load it whichever way it runs.
# Absolute paths: /usr/bin/perl is hardened, and dyld refuses relative
# library paths there (the app passes absolute bundle paths too).
READER_LIB="${PWD}/${APP}/Contents/Frameworks/libCoveNowPlaying.dylib"
READER_PL="${PWD}/${APP}/Contents/Resources/NowPlaying/cove-now-playing.pl"
echo "${BOLD}==> Now Playing reader${RESET}"
if [[ -f "${READER_LIB}" && -f "${READER_PL}" ]]; then
    READER_ARCHS="$(lipo -archs "${READER_LIB}" 2>/dev/null)"
    if /usr/bin/perl "${READER_PL}" "${READER_LIB}" </dev/null >"${LOG_DIR}/reader.out" 2>"${LOG_DIR}/reader.log" \
       && LC_ALL=C grep -aq ready "${LOG_DIR}/reader.out"; then
        record "Now Playing reader (perl + dylib)" PASS "${READER_ARCHS}"
    else
        sed 's/^/    /' "${LOG_DIR}/reader.log"
        record "Now Playing reader (perl + dylib)" FAIL "did not start; Cove falls back to AppleScript"
    fi
else
    record "Now Playing reader (perl + dylib)" FAIL "not in the bundle"
fi

# --- 5. Info.plist -----------------------------------------------------------
echo "${BOLD}==> Info.plist${RESET}"
if [[ -f "${PLIST}" ]] && plutil -lint "${PLIST}"; then
    record "plutil -lint" PASS
    PLIST_OK=1
    for key in LSUIElement NSScreenCaptureUsageDescription NSAudioCaptureUsageDescription NSAppleEventsUsageDescription CFBundleIdentifier LSMinimumSystemVersion; do
        if ! /usr/libexec/PlistBuddy -c "Print :${key}" "${PLIST}" >/dev/null 2>&1; then
            echo "    ${RED}missing key ${key}${RESET}"
            PLIST_OK=0
        fi
    done
    if [[ "$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' "${PLIST}" 2>/dev/null)" != "true" ]]; then
        echo "    ${RED}LSUIElement is not true${RESET}"
        PLIST_OK=0
    fi
    # Music alone asks for nothing it doesn't use.
    if /usr/libexec/PlistBuddy -c "Print :NSCalendarsFullAccessUsageDescription" "${PLIST}" >/dev/null 2>&1; then
        echo "    ${RED}calendar usage string present in a build without the Calendar mod${RESET}"
        PLIST_OK=0
    fi
    if [[ "${PLIST_OK}" == 1 ]]; then
        record "required plist keys" PASS
    else
        record "required plist keys" FAIL
    fi
else
    record "plutil -lint" FAIL "${PLIST} missing or invalid"
fi

# --- 5b. App icon -------------------------------------------------------------
ICNS="${APP}/Contents/Resources/AppIcon.icns"
if [[ -f "${ICNS}" ]] && [[ "$(head -c 4 "${ICNS}")" == "icns" ]] \
   && [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "${PLIST}" 2>/dev/null)" == "AppIcon" ]]; then
    record "app icon (icns + CFBundleIconFile)" PASS "$(wc -c <"${ICNS}" | tr -d ' ') bytes"
else
    record "app icon (icns + CFBundleIconFile)" FAIL "AppIcon.icns missing/invalid or plist key absent"
fi

# --- 6. Code signature -------------------------------------------------------
echo "${BOLD}==> codesign${RESET}"
if [[ -d "${APP}" ]] && codesign --verify --deep --strict --verbose=2 "${APP}" >"${LOG_DIR}/codesign.log" 2>&1; then
    sed 's/^/    /' "${LOG_DIR}/codesign.log"
    record "codesign --verify" PASS "$(codesign -dv "${APP}" 2>&1 | awk -F= '/^Signature/{print $2}')"
else
    [[ -f "${LOG_DIR}/codesign.log" ]] && sed 's/^/    /' "${LOG_DIR}/codesign.log"
    record "codesign --verify" FAIL
fi
# Quarantine, Finder info and resource forks break codesign or Gatekeeper.
# macOS adds com.apple.provenance (and com.apple.macl) by itself once the app
# has been launched - the self-test above does that - and they don't touch
# the signature, so those only get a mention.
if [[ -d "${APP}" ]]; then
    XATTRS="$(xattr -r "${APP}" 2>/dev/null | awk -F': ' '{print $NF}' | sort -u | tr '\n' ' ')"
    BAD=""
    for attr in ${XATTRS}; do
        case "${attr}" in
            com.apple.provenance|com.apple.macl) ;;
            *) BAD="${BAD}${attr} " ;;
        esac
    done
    if [[ -n "${BAD}" ]]; then
        echo "    ${RED}found: ${BAD}${RESET}- run: xattr -cr ${APP}"
        record "no blocking extended attributes" FAIL "${BAD% }"
    elif [[ -n "${XATTRS}" ]]; then
        record "no blocking extended attributes" PASS "macOS-managed only: ${XATTRS% }"
    else
        record "no blocking extended attributes" PASS
    fi
else
    record "no blocking extended attributes" FAIL "app bundle missing"
fi

# --- Summary -----------------------------------------------------------------
PASS_COUNT=0
SKIP_COUNT=0
echo
echo "${BOLD}──────────────── Summary ────────────────${RESET}"
for i in "${!NAMES[@]}"; do
    status="${RESULTS[$i]}"
    case "${status}" in
        PASS*) color="${GREEN}"; PASS_COUNT=$((PASS_COUNT + 1)) ;;
        SKIP*) color="${YELLOW}"; SKIP_COUNT=$((SKIP_COUNT + 1)) ;;
        *)     color="${RED}" ;;
    esac
    detail=""
    [[ "${status}" == *" - "* ]] && detail="(${status#* - })"
    printf "  %s%-6s%s %-46s %s\n" "${color}" "${status%% *}" "${RESET}" "${NAMES[$i]}" "${detail}"
done
echo "${BOLD}─────────────────────────────────────────${RESET}"
printf "  Totals: %d passed, %d failed, %d skipped\n" "${PASS_COUNT}" "${FAILURES}" "${SKIP_COUNT}"
if [[ "${FAILURES}" -eq 0 ]]; then
    echo "${GREEN}${BOLD}ALL CHECKS PASSED${RESET}  ->  open ${APP}"
    exit 0
else
    echo "${RED}${BOLD}${FAILURES} CHECK(S) FAILED${RESET}  (logs in ${LOG_DIR}/)"
    exit 1
fi
