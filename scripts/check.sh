#!/usr/bin/env bash
# SwilChain's checks. They run on your Mac and need no server: `scripts/check.sh <check> [arguments]`, from any directory.
# Each check prints one OK/FAIL line and at most 20 more, and exits non-zero on FAIL. Full logs stay in $CHECK_LOGS
# (default .build/checks). A failure with a location prints as `file:line: error: …`, which terminals and editors link.
#
#   all [--if-new]                      every check that a merge into main and a release need, one line each; with --if-new
#                                       not again for committed files that passed on this Mac with the same Xcode
#   toolchain                           record the OS, Xcode, Swift and SDK versions
#   test [swift test arguments]         build with warnings as errors, then run XCTest; name each failed test with its first
#                                       assertion, or the test that crashed; with --sanitize=thread, applies
#                                       scripts/tsan-suppressions.txt unless TSAN_OPTIONS is set
#   ios [Class[/test]...]               run the tests on an iPhone simulator that is made for this and deleted again; without an
#                                       iOS Simulator runtime, compile every product for it and say so
#   require <log> <Class/test>...       fail unless each named test passed in <log>: not missing, skipped or failed
#   docc [module...]                    build the DocC archives (default all 13)
#   api [base]                          compare the public API with <base> (default the latest release tag)
#   repeat <runs> <seconds> <filter>    rerun the filtered tests until one fails, at most <runs> times or <seconds>
#   coverage                            line coverage per product of Sources/SwilChain*, and its least-tested files
#   smoke                               build and run Tests/Consumer's Smoke and its tests, a client that uses plain imports only
#   sample                              build the app Examples/Assistant.swiftpm for the iPhone simulator, as Xcode does
#   bench <base> [rounds]               Tests/Consumer's Bench against <base> and this checkout, alternately, on one machine
#
# The checks use the selected Xcode. For another one, name it: DEVELOPER_DIR=/Applications/<Xcode>.app/Contents/Developer.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd) && cd "$ROOT" || exit 1
LOGS=${CHECK_LOGS:-$ROOT/.build/checks}
mkdir -p "$LOGS"
STRICT=(-Xswiftc -warnings-as-errors)   # the same flags for every build in .build, so that no check compiles another's work again

rel() { local p=${1#"$ROOT"/}; echo "${p#./}"; }

# Reads XCTest output: one record per failed, skipped or unfinished test, plus the totals and compiler errors.
parse_xctest() {
    sed 's/\x1b\[[0-9;]*m//g' "$1" | awk '
    function name(s) { sub(/^[A-Za-z0-9_]+\./, "", s); sub(/ /, ".", s); return s }
    match($0, /^Test Case .-\[[A-Za-z0-9_.]+ [A-Za-z0-9_]+\]. started/) {
        t = $0; sub(/^Test Case .-\[/, "", t); sub(/\]. started.*/, "", t); cur = name(t); open[cur] = 1; next }
    match($0, /^Test Case .-\[[A-Za-z0-9_.]+ [A-Za-z0-9_]+\]. (passed|failed|skipped)/) {
        t = $0; sub(/^Test Case .-\[/, "", t); state = t; sub(/\]. .*/, "", t); t = name(t); delete open[t]
        sub(/^[^]]*\]. /, "", state); sub(/ .*/, "", state)
        if (state == "failed" && !(t in failed)) { failed[t] = "|||" ; order[++n] = t }
        if (state == "skipped") skipped[t] = (t in why) ? why[t] : ""
        cur = ""; next }
    /: error: -\[[A-Za-z0-9_.]+ [A-Za-z0-9_]+\] : / {
        loc = $0; sub(/: error: -\[.*/, "", loc); t = $0; sub(/^.*: error: -\[/, "", t); msg = t; sub(/\] : .*/, "", t)
        sub(/^[^]]*\] : /, "", msg); t = name(t)
        if (!(t in first)) { first[t] = loc "|" msg }
        next }
    /: -\[[A-Za-z0-9_.]+ [A-Za-z0-9_]+\] : Test skipped/ {
        t = $0; sub(/^.*: -\[/, "", t); msg = t; sub(/\] : .*/, "", t); sub(/^.*Test skipped( - )?/, "", msg); why[name(t)] = msg; next }
    /ThreadSanitizer: |AddressSanitizer: |Fatal error: |Assertion failed: |Precondition failed: |Exited with (unexpected )?signal code/ {
        if (crash == "") { crash = $0; crashtest = cur } ; next }
    /^\/.*\.swift:[0-9]+:[0-9]+: error: / { if (errors < 10) print "E\t" $0; errors++; next }
    /Executed [0-9]+ tests?, with/ { total = $0 }
    END {
        for (i = 1; i <= n; i++) { t = order[i]; print "F\t" t "\t" ((t in first) ? first[t] : "|no assertion message") }
        for (t in skipped) print "S\t" t "\t" ((t in why) ? why[t] : skipped[t])
        for (t in open) print "U\t" t
        if (crash != "") print "C\t" crashtest "\t" crash
        if (total != "") {
            ex = total; sub(/.*Executed /, "", ex); sub(/ .*/, "", ex)
            sk = 0; if (total ~ /tests? skipped/) { sk = total; sub(/.*with /, "", sk); sub(/ .*/, "", sk) }
            fa = total; sub(/.* and /, "", fa); sub(/.*with /, "", fa); sub(/ .*/, "", fa)
            print "T\t" ex "\t" sk "\t" fa
        }
    }'
}

# report <log> <exit status> [label]: the OK/FAIL line for a test run, with each failure named.
report() {
    local log=$1 status=$2 label=${3:-tests} records total=() lines=0
    records=$(parse_xctest "$log")
    IFS=$'\t' read -r _ ex sk fa <<< "$(grep '^T' <<< "$records" | tail -1)"
    local failed; failed=$(grep -c '^F' <<< "$records")
    if [ "$status" = 0 ] && [ "$failed" = 0 ] && ! grep -q '^C' <<< "$records"; then
        echo "OK: $label: $(( ${ex:-0} - ${sk:-0} )) of ${ex:-0} tests passed${sk:+, $sk skipped}" | sed 's/, 0 skipped//'
        grep '^S' <<< "$records" | head -5 | while IFS=$'\t' read -r _ t why; do echo "  skipped $t: $why"; done
        return 0
    fi
    if [ "$failed" -gt 0 ]; then
        echo "FAIL: $label: $failed of ${ex:-?} tests failed"
        grep '^F' <<< "$records" | while IFS=$'\t' read -r _ t detail; do
            local loc=${detail%%|*} msg=${detail#*|} file line
            file=$(rel "${loc%:*}"); line=${loc##*:}; [ "$file" = "$line" ] && { file=""; line=""; }
            lines=$((lines + 1)); [ $lines -le 18 ] && echo "  ${file:+$file:$line: error: }$t: ${msg:0:160}"
        done
    elif grep -q '^C' <<< "$records"; then
        IFS=$'\t' read -r _ t why <<< "$(grep '^C' <<< "$records" | head -1)"
        echo "FAIL: $label: ${t:-outside a test}: ${why:0:200}"
        grep '^U' <<< "$records" | head -5 | while IFS=$'\t' read -r _ u; do echo "  unfinished: $u"; done
    elif grep -q '^E' <<< "$records"; then
        echo "FAIL: $label: the tests did not compile"
        grep '^E' <<< "$records" | head -10 | cut -f2- | while read -r e; do echo "  $(rel "$e" | cut -c1-200)"; done
    else
        echo "FAIL: $label: swift test exited $status without a failed test"
        grep -v '^\s*$' "$log" | tail -8 | cut -c1-200 | sed 's/^/  /'
    fi
    echo "  full log: $log"; return 1
}

check_toolchain() {
    local xcode swift sdk line
    xcode=$(xcodebuild -version 2>/dev/null | awk 'NR == 1 { v = $2 } /Build version/ { b = $3 } END { print "Xcode " v " (" b ")" }')
    swift=$(swift --version 2>&1 | sed -n 's/.*Swift version \([^ ]*\).*/\1/p' | head -1)
    sdk="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null) ($(xcrun --sdk macosx --show-sdk-build-version 2>/dev/null))"
    line="macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion), $(uname -m)), $xcode, Swift $swift, macOS SDK $sdk"
    echo "OK: $line"
}

check_test() {
    local log="$LOGS/test.log" label="swift test${*:+ $*}"
    # Under Thread Sanitizer, apply the reviewed suppressions (quoted: the checkout path may contain spaces).
    if [[ " $* " == *" --sanitize=thread "* && -z "${TSAN_OPTIONS:-}" ]]; then
        TSAN_OPTIONS="suppressions='$ROOT/scripts/tsan-suppressions.txt'" swift test "${STRICT[@]}" "$@" > "$log" 2>&1
    else swift test "${STRICT[@]}" "$@" > "$log" 2>&1; fi
    report "$log" $? "$label"
}

# An iPhone app is the other half of what the products are for, and a file that only a Mac can run compiles there without a word.
check_ios() {
    local log="$LOGS/ios.log" sdk version="" runtime="" type sim="" only=() t build
    sdk=$(xcrun --sdk iphonesimulator --show-sdk-path 2> /dev/null) || { echo "FAIL: ios: no iOS SDK: this check needs Xcode, not only the Command Line Tools"; return 1; }
    read -r version runtime <<< "$(xcrun simctl list runtimes available 2> /dev/null | sed -nE 's/^iOS ([0-9.]+) .* - (com\.apple\.[A-Za-z.]+\.iOS-[0-9-]+).*/\1 \2/p' | tail -1)"
    if [ -n "$runtime" ]; then   # a simulator of its own, so that none of yours is changed: of the newest iPhone that this iOS runs on
        for type in $(xcrun simctl list devicetypes | sed -nE 's/.*\((com\.apple\.CoreSimulator\.SimDeviceType\.iPhone-[^)]+)\).*/\1/p'); do
            sim=$(xcrun simctl create "swilchain-check-$$" "$type" "$runtime" 2> /dev/null) && break
        done
    fi
    if [ -z "$sim" ]; then
        swift build "${STRICT[@]}" --triple "$(uname -m)-apple-ios17.0-simulator" --sdk "$sdk" --scratch-path "$LOGS/ios-compile" > "$log" 2>&1 || {
            echo "FAIL: ios: the products do not compile for iOS"
            sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -E '^/.*error: ' | sort -u | head -10 | while read -r t; do echo "  $(rel "$t" | cut -c1-200)"; done
            echo "  full log: $log"; return 1; }
        echo "OK: ios: every product compiles; its tests did not run: no iOS Simulator is installed (xcodebuild -downloadPlatform iOS)"; return 0
    fi
    trap 'xcrun simctl shutdown '"$sim"' > /dev/null 2>&1; xcrun simctl delete '"$sim"' > /dev/null 2>&1' EXIT
    for t in "$@"; do only+=("-only-testing:SwilChainTests/$t"); done
    # Not in .build: macOS guards what is in Documents, on the Desktop and in Downloads, and with the tests of a checkout there the simulator waits without
    # a word until xcodebuild gives up. Started beforehand, so that a simulator that does not start is named as the reason.
    build="${TMPDIR:-/tmp}/swilchain-ios-$(cksum <<< "$ROOT" | cut -d' ' -f1)"
    xcrun simctl boot "$sim" > "$log" 2>&1 && xcrun simctl bootstatus "$sim" >> "$log" 2>&1 || { echo "FAIL: ios: the simulator did not start"; tail -3 "$log"; return 1; }
    xcodebuild test -scheme SwilChain-Package -destination "platform=iOS Simulator,id=$sim" -derivedDataPath "$build" \
        SWIFT_TREAT_WARNINGS_AS_ERRORS=YES ${only[@]+"${only[@]}"} > "$log" 2>&1
    report "$log" $? "iPhone simulator, iOS $version"
}

check_require() {
    local log=$1; shift
    local records missing=() passed=() skip fail
    records=$(parse_xctest "$log")
    for want in "$@"; do
        local cls=${want%%/*} fn=${want#*/} t="${want%%/*}.${want#*/}"
        if grep -qE "^Test Case .-\[[A-Za-z0-9_]+\.$cls $fn\]. passed" "$log"; then passed+=("$t")
        elif skip=$(awk -F'\t' -v t="$t" '$1 == "S" && $2 == t { print $3; found = 1 } END { exit !found }' <<< "$records"); then
            missing+=("$t: skipped (${skip:-no reason given})")
        elif fail=$(awk -F'\t' -v t="$t" '$1 == "F" && $2 == t { sub(/^[^|]*\|/, "", $3); print $3; found = 1 } END { exit !found }' <<< "$records"); then
            missing+=("$t: failed (${fail:0:140})")
        elif grep -qE "^Test Case .-\[[A-Za-z0-9_]+\.$cls $fn\]. started" "$log"; then missing+=("$t: started but did not finish")
        else missing+=("$t: missing from the run"); fi
    done
    if [ ${#missing[@]} = 0 ]; then echo "OK: required tests passed: ${passed[*]}"; return 0; fi
    echo "FAIL: ${#missing[@]} of $# required tests did not pass"
    for m in "${missing[@]}"; do echo "  $m"; done
    return 1
}

check_docc() {
    local modules=("$@") m
    if [ $# = 0 ]; then for m in Sources/SwilChain*; do modules+=("${m#Sources/}"); done; fi
    # Symbol graphs are written when a module compiles, so they stay with the build that wrote them.
    local sg="$LOGS/docc-build/symbol-graphs" out="$LOGS/docc" log="$LOGS/docc.log"
    rm -rf "$out" "$sg"/*.only; mkdir -p "$sg" "$out"; : > "$log"
    local build=(swift build --scratch-path "$LOGS/docc-build" -Xswiftc -emit-symbol-graph -Xswiftc -emit-symbol-graph-dir -Xswiftc "$sg")
    if [ $# = 0 ]; then "${build[@]}" >> "$log" 2>&1 || { echo "FAIL: symbol graphs did not build"; tail -15 "$log"; return 1; }
    else for m in "${modules[@]}"; do "${build[@]}" --target "$m" >> "$log" 2>&1 || { echo "FAIL: $m symbol graph did not build"; tail -15 "$log"; return 1; }; done; fi
    shopt -s nullglob
    for m in "${modules[@]}"; do
        mkdir -p "$sg/$m.only"; cp "$sg/$m".symbols.json "$sg/$m"@*.symbols.json "$sg/$m.only/" 2>/dev/null
        local catalog=(); [ -d "Sources/$m/$m.docc" ] && catalog=("Sources/$m/$m.docc")
        xcrun docc convert ${catalog[@]+"${catalog[@]}"} --fallback-display-name "$m" --fallback-bundle-identifier "org.swilchain.$m" \
            --additional-symbol-graph-dir "$sg/$m.only" --output-path "$out/$m.doccarchive" >> "$log" 2>&1 \
            || { echo "FAIL: docc convert failed for $m"; tail -15 "$log"; return 1; }
    done
    local built; built=$(find "$out" -maxdepth 1 -name '*.doccarchive' | wc -l | tr -d ' ')
    [ "$built" = ${#modules[@]} ] || { echo "FAIL: $built of ${#modules[@]} DocC archives built"; return 1; }
    echo "OK: $built DocC archives"
}

check_api() {
    local base=${1:-} log="$LOGS/api.log" breaks count=0 notes status
    if [ -z "$base" ]; then
        base=$(git describe --tags --abbrev=0 --match '[0-9]*.[0-9]*.[0-9]*' 2>/dev/null) \
            || { echo "FAIL: public API not compared: no release tag is reachable from HEAD (try git fetch --tags)"; return 1; }
    fi
    git rev-parse -q --verify "$base^{commit}" > /dev/null || { echo "FAIL: public API not compared: $base is not in this checkout"; return 1; }
    # A folder of its own: the comparison builds without the flags of the other checks, and it keeps the built release there.
    swift package --scratch-path "$LOGS/api-build" diagnose-api-breaking-changes "$base" > "$log" 2>&1; status=$?
    breaks=$(sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -E 'API breakage: ' | grep -v '^<unknown>' | sed 's/^[[:space:]]*//; s/^💔 //')
    [ -n "$breaks" ] && count=$(wc -l <<< "$breaks" | tr -d ' ')
    notes=$(sed -n 's/^Skipping \([^ ]*\) because it does not exist in the baseline.*/\1 (not in the baseline)/p; s/^Skipping \(.*\)/\1/p' "$log" | sort -u | head -4)
    if [ $status != 0 ] && [ "$count" = 0 ]; then
        echo "FAIL: public API not compared with $base: the comparison tool failed (exit $status)"
        sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -v '^\s*$' | tail -12 | cut -c1-200 | sed 's/^/  /'
        echo "  full log: $log"; return 1
    fi
    # The maintainer's policy: intentional API changes are allowed, and each one is noted under Unreleased in CHANGELOG.md.
    if [ "$count" = 0 ]; then echo "OK: public API unchanged since $base: no breaking changes"
    else echo "OK: public API changed since $base: $count breaking change(s); note each one under Unreleased in CHANGELOG.md"; fi
    [ -n "$notes" ] && sed 's/^/  not compared: /' <<< "$notes"
    [ "$count" -gt 0 ] && head -15 <<< "$breaks" | cut -c1-200 | sed 's/^/  /'
    [ "$count" -gt 15 ] && echo "  … $((count - 15)) more in $log"
    return 0
}

check_repeat() {
    [ $# = 3 ] || { echo "FAIL: usage: check.sh repeat <runs> <seconds> <filter>"; return 1; }
    local runs=$1 budget=$2 filter=$3 log="$LOGS/repeat.log" n=0 start ex note=""
    swift build --build-tests "${STRICT[@]}" > "$LOGS/repeat-build.log" 2>&1 || { report "$LOGS/repeat-build.log" 1 "repeat build"; return 1; }
    start=$SECONDS
    while [ $n -lt "$runs" ] && [ $((SECONDS - start)) -lt "$budget" ]; do
        n=$((n + 1))
        swift test --skip-build --filter "$filter" > "$log" 2>&1 || { report "$log" 1 "run $n of $runs ($filter)"; return 1; }
    done
    ex=$(parse_xctest "$log" | grep '^T' | tail -1 | cut -f2)
    [ "${ex:-0}" -gt 0 ] || { echo "FAIL: repeat: the filter $filter matched no tests"; return 1; }
    [ $n -lt "$runs" ] && note=", stopped by the ${budget} s budget"
    echo "OK: $n runs of $ex tests passed ($filter) in $((SECONDS - start)) s$note"
}

check_coverage() {
    local scratch="$LOGS/coverage" log="$LOGS/coverage.log" json
    swift test --enable-code-coverage --scratch-path "$scratch" > "$log" 2>&1
    report "$log" $? "swift test --enable-code-coverage" > "$LOGS/coverage-test.txt" || { cat "$LOGS/coverage-test.txt"; return 1; }
    # SwiftPM writes llvm-cov's export for the run; --show-codecov-path finds it in either build layout.
    json=$(swift test --show-codecov-path --scratch-path "$scratch" 2> /dev/null | tail -1)
    [ -f "$json" ] || { echo "FAIL: no coverage export at ${json:-the path swift test reports}"; return 1; }
    local rows; rows=$(jq -r --arg root "$ROOT/" '.data[0].files[] | select(.filename | startswith($root + "Sources/SwilChain"))
        | [(.filename | ltrimstr($root)), .summary.lines.count, .summary.lines.covered] | @tsv' "$json")
    [ -n "$rows" ] || { echo "FAIL: coverage has no Sources/SwilChain* files"; return 1; }
    local table; table=$(awk -F'\t' '{ split($1, p, "/"); c[p[2]] += $2; v[p[2]] += $3; tc += $2; tv += $3 }
        END { for (m in c) printf "%s\t%d\t%d\t%.1f\n", m, v[m], c[m], c[m] ? 100 * v[m] / c[m] : 0; printf "Overall\t%d\t%d\t%.1f\n", tv, tc, 100 * tv / tc }' <<< "$rows" | sort)
    local overall; overall=$(grep '^Overall' <<< "$table")
    IFS=$'\t' read -r _ tv tc tp <<< "$overall"
    echo "OK: line coverage of Sources/SwilChain*: $tv / $tc lines ($tp%)"
    grep -v '^Overall' <<< "$table" | awk -F'\t' '{ printf "  %-26s %5.1f%%  %5d / %d\n", $1, $4, $2, $3 }'
    echo "  most untested lines:"
    awk -F'\t' '{ printf "%d\t%s\t%d\t%d\n", $2 - $3, $1, $3, $2 }' <<< "$rows" | sort -rn | head -4 \
        | awk -F'\t' '{ printf "    %-52s %4d of %d lines untested\n", $2, $1, $4 }'
}

consumer_build() {   # consumer_build <swilchain path> <scratch> <product> <configuration>
    SWILCHAIN_PATH=$1 swift build --package-path "$ROOT/Tests/Consumer" --manifest-cache none --scratch-path "$2" \
        --product "$3" -c "$4" > "$LOGS/consumer-$3-$(basename "$2").log" 2>&1
}

check_smoke() {
    local scratch="$LOGS/consumer" log
    log="$LOGS/consumer-Smoke-$(basename "$scratch").log"
    consumer_build "$ROOT" "$scratch" Smoke debug || {
        echo "FAIL: the public consumer did not build with plain imports"
        sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -E '^/.*error: ' | head -10 | while read -r e; do echo "  $(rel "$e" | cut -c1-200)"; done
        echo "  full log: $log"; return 1; }
    "$scratch/debug/Smoke" || return 1
    log="$LOGS/consumer-tests.log"
    SWILCHAIN_PATH=$ROOT swift test --package-path "$ROOT/Tests/Consumer" --manifest-cache none --scratch-path "$scratch" > "$log" 2>&1 || {
        echo "FAIL: the public consumer's tests"
        sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -E 'error:' | head -10 | while read -r e; do echo "  $(rel "$e" | cut -c1-200)"; done
        echo "  full log: $log"; return 1; }
    echo "OK: consumer tests ($(grep -Eo 'Executed [0-9]+ tests?' "$log" | tail -1 | grep -Eo '[0-9]+') passed)"
}

check_sample() {
    local log="$LOGS/sample.log"
    (cd "$ROOT/Examples/Assistant.swiftpm" && xcodebuild -scheme Assistant -destination 'generic/platform=iOS Simulator' -derivedDataPath "$LOGS/sample-build" \
        "ARCHS=$(uname -m)" build) > "$log" 2>&1 || {
        echo "FAIL: the sample app did not build"
        grep -E '^/.*error: |xcodebuild: error' "$log" | sort -u | head -10 | while read -r e; do echo "  $(rel "$e" | cut -c1-200)"; done
        echo "  full log: $log"; return 1; }
    echo "OK: the sample app builds for iPhone and iPad"
}

check_bench() {
    [ $# -gt 0 ] || { echo "FAIL: usage: check.sh bench <base> [rounds]"; return 1; }
    local base=$1 rounds=${2:-5} limit=${BENCH_MAX_RATIO:-1.3} floor=${BENCH_MIN_SECONDS:-0.05}
    git rev-parse -q --verify "$base^{commit}" > /dev/null || { echo "FAIL: bench: $base is not in this checkout"; return 1; }
    local wt="$LOGS/bench-base/swilchain-public"
    drop_base() { git worktree remove --force "$wt" > /dev/null 2>&1; rm -rf "$wt"; git worktree prune; }
    drop_base
    git worktree add --detach "$wt" "$base" > "$LOGS/bench-worktree.log" 2>&1 || { echo "FAIL: bench: cannot check out $base"; tail -3 "$LOGS/bench-worktree.log"; return 1; }
    consumer_build "$wt" "$LOGS/bench-old" Bench release || { drop_base; echo "FAIL: bench does not build against $base"; tail -5 "$LOGS/consumer-Bench-bench-old.log"; return 1; }
    consumer_build "$ROOT" "$LOGS/bench-new" Bench release || { echo "FAIL: bench does not build against this checkout"; tail -5 "$LOGS/consumer-Bench-bench-new.log"; return 1; }
    local old="$LOGS/bench-old/release/Bench" new="$LOGS/bench-new/release/Bench" r
    : > "$LOGS/bench-old.txt"; : > "$LOGS/bench-new.txt"
    for r in $(seq 1 "$rounds"); do   # alternate the order, so a machine that speeds up or slows down affects both alike
        if [ $((r % 2)) = 1 ]; then "$old" >> "$LOGS/bench-old.txt" && "$new" >> "$LOGS/bench-new.txt"
        else "$new" >> "$LOGS/bench-new.txt" && "$old" >> "$LOGS/bench-old.txt"; fi || {
            drop_base; echo "FAIL: bench run $r failed"; grep -h FAIL "$LOGS"/bench-*.txt | head -3; return 1; }
    done
    drop_base
    local result; result=$(awk -v limit="$limit" -v floor="$floor" '
        function median(list,   n, a, i, j, t) { n = split(list, a, " "); for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (a[j] < a[i]) { t = a[i]; a[i] = a[j]; a[j] = t }
            return n % 2 ? a[(n + 1) / 2] : (a[n / 2] + a[n / 2 + 1]) / 2 }
        FNR == 1 { side = (FILENAME ~ /bench-old\.txt$/) ? "old" : "new" }
        NF == 2 && $1 !~ /FAIL/ { v[side, $1] = v[side, $1] " " $2; names[$1] = 1 }
        END { for (m in names) { o = median(v["old", m]); n = median(v["new", m]); ratio = o > 0 ? n / o : 0
                slow = (ratio > limit && n - o > floor) ? "SLOWER" : ""; printf "%s\t%.3f\t%.3f\t%.2f\t%s\n", m, o, n, ratio, slow } }' \
        "$LOGS/bench-old.txt" "$LOGS/bench-new.txt" | sort)
    local slower; slower=$(awk -F'\t' '$5 == "SLOWER" { print $1 }' <<< "$result" | paste -sd, -)
    if [ -n "$slower" ]; then echo "FAIL: bench: $slower more than ${limit}× slower than $base (median of $rounds rounds, same corpus)"
    else echo "OK: bench: no metric more than ${limit}× slower than $base (median of $rounds rounds, same corpus)"; fi
    awk -F'\t' -v b="${base:0:10}" '{ printf "  %-16s %s %7.3f s   this %7.3f s   %5.2f× %s\n", $1, b, $2, $3, $4, $5 }' <<< "$result"
    [ -z "$slower" ]
}

# One check of `all`: its first line when it passes, all it printed when it fails.
step() {
    local out
    if out=$("$@" 2>&1); then head -1 <<< "$out" | cut -c1-160; else echo "$out"; return 1; fi
}

# The tests whose outcome depends on how tasks interleave: they cancel turns or run tools at the same time. Such a test can pass
# most runs (one failed 1 run in 7, another 1 in 150), so a single run proves little.
INTERLEAVED='AgentStreamTests|ToolAgentMiddlewareTests/testCancellingATurn|ExamplesTests/testShowEndsACancelledTurn|InterruptionTests/testCancell|Capture[A-Za-z]+Tests'

# What a run of `all` was about: these files, the release that the API is compared with, this macOS and this Xcode. Nothing when
# there are uncommitted changes, because nobody could name them afterwards.
state() {
    [ -z "$(git status --porcelain)" ] || return 1
    echo "all $(git rev-parse 'HEAD^{tree}') $(git describe --tags --abbrev=0 2> /dev/null) $(sw_vers -buildVersion) $(xcodebuild -version 2> /dev/null | tail -1 | tr -d ' ')"
}

check_all() {
    local start=$SECONDS failed=0 rev others="$LOGS/all-others.txt" pid seen before
    seen=$(git rev-parse --path-format=absolute --git-common-dir)/checks-passed; before=$(state || true)
    if [ "${1:-}" = --if-new ] && [ -n "$before" ] && grep -qxF "$before" "$seen" 2> /dev/null; then
        echo "OK: all checks passed before for exactly the files of $(git rev-parse --short HEAD)"; return 0
    fi
    rev=$(git rev-parse --short HEAD); [ -z "$(git status --porcelain)" ] || rev+=" + uncommitted changes"
    check_toolchain
    # These have their own build folders, so they run beside the tests: in a process group of their own, which ctrl-c ends too.
    set -m
    { bad=0; step check_smoke || bad=1; step check_docc || bad=1; step check_api || bad=1; step check_sample || bad=1; step check_ios || bad=1; exit $bad; } < /dev/null > "$others" 2>&1 & pid=$!
    set +m
    trap 'kill -- -$pid 2> /dev/null; exit 130' INT TERM
    if step check_test; then
        # FoundationModelsLLM needs macOS 26. Its regressions must have run there, not been skipped or left out of the build.
        if [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ]; then
            step check_require "$LOGS/test.log" FoundationModelsLLMTests/testRepeatedIdenticalCallsReplayTheirOwnResults \
                FoundationModelsLLMTests/testCancelledCallNeverReachesTheModel \
                FoundationModelsLLMTests/testCallCancelledDuringTheAvailabilityQueryNeverReachesTheModel || failed=1
        else echo "note: this macOS has no FoundationModels, so SwilChainFoundationModels was not tested"; fi
        step check_repeat 60 60 "$INTERLEAVED" || failed=1
    else failed=1; fi
    wait $pid || failed=1
    trap - INT TERM
    cat "$others"
    if [ $failed = 0 ] && [ -n "$before" ] && [ "$(state)" = "$before" ]; then echo "$before" >> "$seen"; fi     # nothing changed while it ran
    if [ $failed = 0 ]; then echo "OK: all checks passed for $rev in $((SECONDS - start)) s"; return 0; fi
    echo "FAIL: not all checks passed for $rev"; return 1
}

cmd=${1:-}; [ $# -gt 0 ] && shift
case $cmd in
    all) check_all "$@" ;;
    toolchain) check_toolchain ;;
    test) check_test "$@" ;;
    ios) check_ios "$@" ;;
    require) check_require "$@" ;;
    docc) check_docc "$@" ;;
    api) check_api "$@" ;;
    repeat) check_repeat "$@" ;;
    coverage) check_coverage ;;
    smoke) check_smoke ;;
    sample) check_sample ;;
    bench) check_bench "$@" ;;
    *) awk 'NR == 1 { next } !/^#/ { exit } { sub(/^# ?/, ""); print }' "$0"; exit 2 ;;
esac
