#!/usr/bin/env bash
# SwilChain's CI checks, runnable on a Mac from the package root: `.github/ci.sh <check> [arguments]`.
# Each check prints one OK/FAIL line and at most 20 more, and exits non-zero on FAIL. Full logs stay in $CI_LOGS
# (default .build/ci). A failure with a location prints as `file:line: error: …`, which terminals and editors link. On GitHub
# Actions a check also adds annotations, a step summary and its full log in a folded group.
#
#   toolchain                           record the OS, Xcode, Swift and SDK versions
#   test [swift test arguments]         run XCTest; name each failed test with its first assertion, or the test that crashed;
#                                       with --sanitize=thread, applies .github/tsan-suppressions.txt unless TSAN_OPTIONS is set
#   require <log> <Class/test>...       fail unless each named test passed in <log>: not missing, skipped or failed
#   docc [module...] [--expect M/Sym]   build the DocC archives (default all 13); --expect checks that M documents Sym
#   api [base]                          compare the public API with <base> (default the latest release tag)
#   repeat <runs> <seconds> <filter>    rerun the filtered tests until one fails, at most <runs> times or <seconds>
#   coverage                            line coverage per product of Sources/SwilChain*, and its least-tested files
#   smoke                               build and run Tests/Consumer's Smoke and its tests, a client that uses plain imports only
#   bench <base> [rounds]               Tests/Consumer's Bench against <base> and this checkout, alternately, on one machine
#   passed <needs JSON> [job...]        fail unless every job of ci.yml passed; only the named jobs may be skipped
set -uo pipefail

ROOT=$(pwd)
LOGS=${CI_LOGS:-$ROOT/.build/ci}
TMP=${RUNNER_TEMP:-$LOGS}
mkdir -p "$LOGS"
ON_GH=${GITHUB_ACTIONS:-}

say_summary() { [ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat >> "$GITHUB_STEP_SUMMARY" || cat > /dev/null; }
# A workflow command; message and property values are escaped as GitHub requires.
esc() { local v=${1//%/%25}; v=${v//$'\r'/%0D}; v=${v//$'\n'/%0A}; [ -n "${2:-}" ] && { v=${v//:/%3A}; v=${v//,/%2C}; }; printf '%s' "$v"; }
annotate() {   # annotate <error|warning|notice> <title> <message> [file] [line]
    [ -n "$ON_GH" ] || return 0
    local props; props="title=$(esc "$2" p)"
    [ -n "${4:-}" ] && props+=",file=$(esc "$4" p)"; [ -n "${5:-}" ] && props+=",line=$5"
    echo "::$1 $props::$(esc "$3")"
}
# The full log, folded, with workflow commands disabled so that log text cannot issue any.
full_log() {
    [ -n "$ON_GH" ] || { echo "  full log: $1"; return 0; }
    local token; token=$(uuidgen)
    echo "::group::Full log: $(basename "$1")"; echo "::stop-commands::$token"; cat "$1"; echo "::$token::"; echo "::endgroup::"
}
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
        full_log "$log"; return 0
    fi
    if [ "$failed" -gt 0 ]; then
        echo "FAIL: $label: $failed of ${ex:-?} tests failed"
        { echo "### $label: $failed failed"; echo; echo "| Test | Where | First assertion |"; echo "|---|---|---|"; } | say_summary
        grep '^F' <<< "$records" | while IFS=$'\t' read -r _ t detail; do
            local loc=${detail%%|*} msg=${detail#*|} file line
            file=$(rel "${loc%:*}"); line=${loc##*:}; [ "$file" = "$line" ] && { file=""; line=""; }
            lines=$((lines + 1)); [ $lines -le 18 ] && echo "  ${file:+$file:$line: error: }$t: ${msg:0:160}"
            annotate error "$t" "$msg" "$file" "$line"
            echo "| \`$t\` | ${file:+$file:$line} | ${msg//|/\\|} |" | say_summary
        done
    elif grep -q '^C' <<< "$records"; then
        IFS=$'\t' read -r _ t why <<< "$(grep '^C' <<< "$records" | head -1)"
        echo "FAIL: $label: ${t:-outside a test}: ${why:0:200}"
        annotate error "${t:-swift test}" "$why"
        grep '^U' <<< "$records" | head -5 | while IFS=$'\t' read -r _ u; do echo "  unfinished: $u"; done
    elif grep -q '^E' <<< "$records"; then
        echo "FAIL: $label: the tests did not compile"
        grep '^E' <<< "$records" | head -10 | cut -f2- | while read -r e; do echo "  $(rel "$e" | cut -c1-200)"; done
    else
        echo "FAIL: $label: swift test exited $status without a failed test"
        grep -v '^\s*$' "$log" | tail -8 | cut -c1-200 | sed 's/^/  /'
    fi
    full_log "$log"; return 1
}

check_toolchain() {
    local xcode swift sdk line
    xcode=$(xcodebuild -version 2>/dev/null | awk 'NR == 1 { v = $2 } /Build version/ { b = $3 } END { print "Xcode " v " (" b ")" }')
    swift=$(swift --version 2>&1 | sed -n 's/.*Swift version \([^ ]*\).*/\1/p' | head -1)
    sdk="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null) ($(xcrun --sdk macosx --show-sdk-build-version 2>/dev/null))"
    line="macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion), $(uname -m)), $xcode, Swift $swift, macOS SDK $sdk"
    echo "OK: $line"
    echo "Toolchain: $line" | say_summary
}

check_test() {
    local log="$LOGS/test.log" label="swift test${*:+ $*}"
    # Under Thread Sanitizer, apply the reviewed suppressions (quoted: the checkout path may contain spaces).
    if [[ " $* " == *" --sanitize=thread "* && -z "${TSAN_OPTIONS:-}" ]]; then
        TSAN_OPTIONS="suppressions='$ROOT/.github/tsan-suppressions.txt'" swift test "$@" > "$log" 2>&1
    else swift test "$@" > "$log" 2>&1; fi
    report "$log" $? "$label"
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
    for m in "${missing[@]}"; do echo "  $m"; annotate error "Required test" "$m"; done
    return 1
}

check_docc() {
    local modules=() expect="" all=0
    while [ $# -gt 0 ]; do case $1 in --expect) expect=$2; shift 2;; *) modules+=("$1"); shift;; esac; done
    if [ ${#modules[@]} = 0 ]; then all=1; for d in Sources/SwilChain*; do modules+=("${d#Sources/}"); done; fi
    # Symbol graphs are written when a module compiles, so they stay with the build that wrote them.
    local sg="$TMP/docc-build/symbol-graphs" out="$TMP/docc" log="$LOGS/docc.log"
    rm -rf "$out" "$sg"/*.only; mkdir -p "$sg" "$out"; : > "$log"
    local build=(swift build --scratch-path "$TMP/docc-build" -Xswiftc -emit-symbol-graph -Xswiftc -emit-symbol-graph-dir -Xswiftc "$sg")
    if [ $all = 1 ]; then "${build[@]}" >> "$log" 2>&1 || { echo "FAIL: symbol graphs did not build"; tail -15 "$log"; return 1; }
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
    if [ -n "$expect" ]; then
        local m=${expect%%/*} sym=${expect#*/} lower page
        lower=$(tr '[:upper:]' '[:lower:]' <<< "$m"); page="$out/$m.doccarchive/data/documentation/$lower/$(tr '[:upper:]' '[:lower:]' <<< "$sym").json"
        if [ ! -f "$page" ]; then
            echo "FAIL: the $m DocC archive has no page for $sym"
            echo "  pages: $(ls "$out/$m.doccarchive/data/documentation/$lower" 2>/dev/null | head -10 | tr '\n' ' ')"
            annotate error "DocC" "$m does not document $sym"; return 1
        fi
        echo "OK: $built DocC archive(s); $m documents $sym"
    else echo "OK: $built DocC archives"; fi
}

check_api() {
    local base=${1:-} log="$LOGS/api.log" outcome detail
    finish_api() {  # finish_api <outcome> <status> <line> [lines...]: one report per outcome, for the log, summary and job output
        local o=$1 st=$2 line=$3; shift 3
        echo "$line"; for l in "$@"; do echo "$l"; done
        { echo "### Public API: $o${base:+ (baseline $base)}"; echo; echo "$line"; [ $# -gt 0 ] && { echo '```'; printf '%s\n' "$@"; echo '```'; }; } | say_summary
        [ -n "${GITHUB_OUTPUT:-}" ] && echo "outcome=$o" >> "$GITHUB_OUTPUT"
        return "$st"
    }
    if [ -z "$base" ]; then
        base=$(git describe --tags --abbrev=0 --match '[0-9]*.[0-9]*.[0-9]*' 2>/dev/null) || {
            annotate error "Public API not compared" "no release tag is reachable from this commit; check that tags were fetched"
            base=""; finish_api "not compared" 1 "FAIL: public API not compared: no release tag is reachable from HEAD (were tags fetched?)"; return; }
    fi
    if ! git rev-parse -q --verify "$base^{commit}" > /dev/null; then
        annotate error "Public API not compared" "baseline $base is not in this checkout"
        finish_api "not compared" 1 "FAIL: public API not compared: baseline $base is not in this checkout"; return
    fi
    swift package diagnose-api-breaking-changes "$base" > "$log" 2>&1; local status=$?
    local breaks; breaks=$(sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -E 'API breakage: ' | grep -v '^<unknown>' | sed 's/^[[:space:]]*//; s/^💔 //')
    local count=0; [ -n "$breaks" ] && count=$(wc -l <<< "$breaks" | tr -d ' ')
    local notes=(); while IFS= read -r l; do [ -n "$l" ] && notes+=("  not compared: $l"); done \
        < <(sed -n 's/^Skipping \([^ ]*\) because it does not exist in the baseline.*/\1 (not in the baseline)/p; s/^Skipping \(.*\)/\1/p' "$log" | sort -u | head -4)
    if [ $status = 0 ] && [ "$count" = 0 ]; then
        finish_api "unchanged" 0 "OK: public API unchanged since $base: no breaking changes" ${notes[@]+"${notes[@]}"}
    elif [ "$count" -gt 0 ]; then
        # The maintainer's policy: intentional API changes are allowed, and each one is noted under Unreleased in CHANGELOG.md.
        annotate warning "Public API changed" "$count changes since $base can break callers; note them under Unreleased in CHANGELOG.md"
        local shown=(${notes[@]+"${notes[@]}"}); while IFS= read -r b; do shown+=("  ${b:0:200}"); done < <(head -15 <<< "$breaks")
        [ "$count" -gt 15 ] && shown+=("  … $((count - 15)) more in $log")
        finish_api "changed" 0 "OK: public API changed since $base: $count $( [ "$count" = 1 ] && echo change || echo changes) can break callers; note them under Unreleased in CHANGELOG.md" "${shown[@]}"
    else
        detail=$(sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -E 'error:|fatal:' | head -1 | cut -c1-200)
        annotate error "Public API not compared" "the comparison with $base failed: ${detail:-exit $status}"
        local tail=(); while IFS= read -r l; do tail+=("  ${l:0:200}"); done < <(sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -v '^\s*$' | tail -12)
        finish_api "not compared" 1 "FAIL: public API not compared with $base: the comparison tool failed (exit $status)" "${tail[@]}"
        full_log "$log"; return 1
    fi
}

check_repeat() {
    local runs=$1 budget=$2 filter=$3 log="$LOGS/repeat.log" n=0 start=$SECONDS
    swift build --build-tests > "$LOGS/repeat-build.log" 2>&1 || { report "$LOGS/repeat-build.log" 1 "repeat build"; return 1; }
    while [ $n -lt "$runs" ] && [ $((SECONDS - start)) -lt "$budget" ]; do
        n=$((n + 1))
        swift test --skip-build --filter "$filter" > "$log" 2>&1 || { report "$log" 1 "run $n of $runs ($filter)"; return 1; }
    done
    local ex; ex=$(parse_xctest "$log" | grep '^T' | tail -1 | cut -f2)
    [ "${ex:-0}" -gt 0 ] || { echo "FAIL: repeat: the filter $filter matched no tests"; return 1; }
    local note=""; [ $n -lt "$runs" ] && note=", stopped by the ${budget} s budget"
    echo "OK: $n runs of $ex tests passed ($filter) in $((SECONDS - start)) s$note"
    echo "Repeat: $n runs of $ex tests passed in $((SECONDS - start)) s$note" | say_summary
}

check_coverage() {
    local scratch="$TMP/coverage" log="$LOGS/coverage.log" json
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
    {
        echo "### Line coverage: $tv / $tc ($tp%)"; echo; echo "| Product | Coverage | Lines |"; echo "|---|---:|---:|"
        awk -F'\t' '{ printf "| %s | %.1f%% | %d / %d |\n", $1, $4, $2, $3 }' <<< "$table"
        echo; echo "Files with the most untested lines:"; echo; echo "| File | Untested | Lines |"; echo "|---|---:|---:|"
        awk -F'\t' '{ printf "%d\t%s\t%d\n", $2 - $3, $1, $2 }' <<< "$rows" | sort -rn | head -15 | awk -F'\t' '{ printf "| %s | %d | %d |\n", $2, $1, $3 }'
    } | say_summary
}

consumer_build() {   # consumer_build <swilchain path> <scratch> <product> <configuration>
    SWILCHAIN_PATH=$1 swift build --package-path "$ROOT/Tests/Consumer" --manifest-cache none --scratch-path "$2" \
        --product "$3" -c "$4" > "$LOGS/consumer-$3-$(basename "$2").log" 2>&1
}

check_smoke() {
    local scratch="$TMP/consumer" log
    log="$LOGS/consumer-Smoke-$(basename "$scratch").log"
    consumer_build "$ROOT" "$scratch" Smoke debug || {
        echo "FAIL: the public consumer did not build with plain imports"
        sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -E '^/.*error: ' | head -10 | while read -r e; do echo "  $(rel "$e" | cut -c1-200)"; done
        full_log "$log"; return 1; }
    "$scratch/debug/Smoke" || return 1
    log="$LOGS/consumer-tests.log"
    SWILCHAIN_PATH=$ROOT swift test --package-path "$ROOT/Tests/Consumer" --manifest-cache none --scratch-path "$scratch" > "$log" 2>&1 || {
        echo "FAIL: the public consumer's tests"
        sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -E 'error:' | head -10 | while read -r e; do echo "  $(rel "$e" | cut -c1-200)"; done
        full_log "$log"; return 1; }
    echo "OK: consumer tests ($(grep -Eo 'Executed [0-9]+ tests?' "$log" | tail -1 | grep -Eo '[0-9]+') passed)"
}

check_bench() {
    local base=$1 rounds=${2:-5} limit=${BENCH_MAX_RATIO:-1.3} floor=${BENCH_MIN_SECONDS:-0.05}
    # A CI checkout has remote-tracking branches only, so a branch name such as `main` resolves as origin/main.
    if ! git rev-parse -q --verify "$base^{commit}" > /dev/null && git rev-parse -q --verify "origin/$base^{commit}" > /dev/null; then
        base="origin/$base"
    fi
    git rev-parse -q --verify "$base^{commit}" > /dev/null || { echo "FAIL: bench: $base is not in this checkout"; return 1; }
    local wt="$TMP/bench-base/swilchain-public"
    drop_base() { git worktree remove --force "$wt" > /dev/null 2>&1; rm -rf "$wt"; git worktree prune; }
    drop_base
    git worktree add --detach "$wt" "$base" > "$LOGS/bench-worktree.log" 2>&1 || { echo "FAIL: bench: cannot check out $base"; tail -3 "$LOGS/bench-worktree.log"; return 1; }
    consumer_build "$wt" "$TMP/bench-old" Bench release || { drop_base; echo "FAIL: bench does not build against $base"; tail -5 "$LOGS/consumer-Bench-bench-old.log"; return 1; }
    consumer_build "$ROOT" "$TMP/bench-new" Bench release || { echo "FAIL: bench does not build against this checkout"; tail -5 "$LOGS/consumer-Bench-bench-new.log"; return 1; }
    local old="$TMP/bench-old/release/Bench" new="$TMP/bench-new/release/Bench" r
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
    { echo "### Benchmark against $base (median of $rounds rounds)"; echo; echo "| Metric | Base s | This s | Ratio |"; echo "|---|---:|---:|---:|"
      awk -F'\t' '{ printf "| %s | %.3f | %.3f | %.2f× %s |\n", $1, $2, $3, $4, $5 }' <<< "$result"; } | say_summary
    [ -z "$slower" ] || { annotate error "Benchmark" "$slower slower than $base by more than ${limit}×"; return 1; }
}

check_passed() {
    local needs=$1 listed skipped bad jobs job; shift
    listed=$(jq -r 'to_entries[] | "\(.key)\t\(.value.result)"' <<< "$needs") || { echo "FAIL: CI: the job results are not JSON"; return 1; }
    skipped=$(awk -F'\t' -v may=" $* " '$2 == "skipped" && index(may, " " $1 " ") { print $1 }' <<< "$listed" | paste -sd' ' -)
    bad=$(awk -F'\t' -v may=" $* " '$1 != "" && $2 != "success" && !($2 == "skipped" && index(may, " " $1 " ")) { print $1 ": " $2 }' <<< "$listed")
    # A job that is missing from the gate's `needs` could fail unnoticed. Only the gate and the release it guards may be.
    jobs=$(awk '/^[a-z]/ { jobs = /^jobs:/ } jobs && /^  [A-Za-z0-9_-]+:/ { sub(/:.*/, ""); print $1 }' "$ROOT/.github/workflows/ci.yml" | grep -vxE 'passed|release')
    for job in $jobs; do
        grep -q "^$job"$'\t' <<< "$listed" || bad+="${bad:+$'\n'}$job: missing from the needs of the job \"passed\""
    done
    if [ -z "$bad" ]; then echo "OK: CI: $(grep -c $'\tsuccess$' <<< "$listed") jobs passed${skipped:+, skipped: $skipped}"; return 0; fi
    echo "FAIL: CI: $(wc -l <<< "$bad" | tr -d ' ') of $(wc -w <<< "$jobs" | tr -d ' ') jobs did not pass"
    while IFS= read -r job; do echo "  $job"; annotate error "CI job" "$job"; done <<< "$bad"
    return 1
}

cmd=${1:-}; [ $# -gt 0 ] && shift
case $cmd in
    toolchain) check_toolchain ;;
    test) check_test "$@" ;;
    require) check_require "$@" ;;
    docc) check_docc "$@" ;;
    api) check_api "$@" ;;
    repeat) check_repeat "$@" ;;
    coverage) check_coverage ;;
    smoke) check_smoke ;;
    bench) check_bench "$@" ;;
    passed) check_passed "$@" ;;
    *) awk 'NR == 1 { next } !/^#/ { exit } { sub(/^# ?/, ""); print }' "$0"; exit 2 ;;
esac
