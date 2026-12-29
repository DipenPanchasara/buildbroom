#!/bin/bash

# Xcode Cleanup Script
# Finds old simulators, stale DerivedData and old device symbols, shows them
# as a numbered list, lets you choose what to remove, and asks before deleting.
# Every planned, kept, declined and deleted item is written to a log file.
#
# Usage:
#   buildbroom xcode                  # in a terminal: list, choose, confirm
#   buildbroom xcode --dry-run        # list only, delete nothing
#   buildbroom xcode --apply          # list, then one question to delete all
#   buildbroom xcode --apply --yes    # delete all, no questions (automation)
#   buildbroom xcode --simulators --days 60
#   buildbroom xcode --all            # every step, including the caches and old logs
#   buildbroom xcode --keep "iPhone 17"    # protect one more simulator name
#   buildbroom xcode --history        # show the log path and its last lines
#
# Without a terminal (a pipe, a scheduled job) it only lists, unless --apply --yes.
# --choose reads your choice from standard input even when it is not a terminal.
#
# At the "Choose" question you can type: all, none, item numbers (1,3,5-8), or a
# step name (simulators, derived-data, device-support, spm-cache, compiler-caches,
# documentation-cache, xcode-logs).
# Mix them with commas, for example: derived-data,2,10-12
#
# Steps (default: the first three):
#   --simulators       simulators unused for --days (including those whose runtime is gone)
#   --derived-data     DerivedData not used for --days
#   --device-support   device symbols of older iOS, watchOS, tvOS and visionOS versions
#                      (newest per device is kept)
#   --spm-cache        the SwiftPM download cache (packages are fetched again)
#   --compiler-caches  the module and SDK caches inside DerivedData
#   --documentation-cache  documentation cached by older Xcode versions, not used for --days
#                      (the newest version is kept)
#   --xcode-logs       device log databases of older Xcode versions, not used for --days
#                      (the newest version is kept)
#   --all              every step above
#
# Never touched: simulator runtimes, Archives, the crash reports in Xcode/DeviceLogs,
# booted simulators, and the simulators named with --keep (one --keep for each).
#
# Log: ~/Library/Logs/BuildBroom/xcode-cleanup.log (one line per operation).

set -uo pipefail

DAYS=30
APPLY=false
ASSUME_YES=false
LIST_ONLY=false
CHOOSE=false
SHOW_HISTORY=false
DO_SIMULATORS=false
DO_DERIVED_DATA=false
DO_DEVICE_SUPPORT=false
DO_SPM_CACHE=false
DO_COMPILER_CACHES=false
DO_DOCUMENTATION=false
DO_XCODE_LOGS=false
KEEP_NAMES=()

# The folders can be moved for the script's own tests.
DEV_DIR="${BB_DEVELOPER_DIR:-$HOME/Library/Developer}"
CACHES_DIR="${BB_CACHES_DIR:-$HOME/Library/Caches}"
LOG_DIR="${BB_CLEANUP_LOG_DIR:-$HOME/Library/Logs/BuildBroom}"
LOG_FILE="$LOG_DIR/xcode-cleanup.log"
DERIVED_ROOTS=("$DEV_DIR/Xcode/DerivedData")
DEVICE_SUPPORT_ROOTS=()
for platform in iOS watchOS tvOS visionOS xrOS; do
    DEVICE_SUPPORT_ROOTS+=("$DEV_DIR/Xcode/$platform DeviceSupport")
done
# Xcode can keep DerivedData somewhere else (Settings > Locations). A location relative to
# each project has no single folder to clean, so only a full path is used.
CUSTOM_DERIVED="${BB_CUSTOM_DERIVED_DATA-$(defaults read com.apple.dt.Xcode IDECustomDerivedDataLocation 2>/dev/null)}"
# shellcheck disable=SC2088  # a literal ~ stored by Xcode is matched here
case "$CUSTOM_DERIVED" in "~/"*) CUSTOM_DERIVED="$HOME/${CUSTOM_DERIVED#\~/}" ;; esac
while [ "${CUSTOM_DERIVED%/}" != "$CUSTOM_DERIVED" ]; do CUSTOM_DERIVED="${CUSTOM_DERIVED%/}"; done
case "$CUSTOM_DERIVED" in
    "$HOME"|"${DERIVED_ROOTS[0]}") ;;
    /*) DERIVED_ROOTS+=("$CUSTOM_DERIVED") ;;
esac
SPM_CACHE="$CACHES_DIR/org.swift.swiftpm"
DOC_CACHE="$DEV_DIR/Xcode/DocumentationCache"
XCODE_LOGS="$DEV_DIR/Xcode/iOS Device Logs"
SIM_DEVICES="$DEV_DIR/CoreSimulator/Devices"

RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
# shellcheck source=libexec/history.sh
source "$(dirname "${BASH_SOURCE[0]}")/history.sh"
NOW="$(date +%s)"
ARGS="$*"
MODE=""
SELECTED=","
N_PLAN=0
PLAN_KB=0
N_DONE=0
N_FAILED=0
DONE_KB=0
PLAN_FILE=""
SIMCTL_DIR=""          # the Xcode whose simctl answered first

usage() { awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "${BASH_SOURCE[0]}"; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --apply) APPLY=true; shift ;;
        --yes|-y) ASSUME_YES=true; shift ;;
        --dry-run) LIST_ONLY=true; shift ;;
        --choose) CHOOSE=true; shift ;;
        --days) DAYS="${2:-}"; shift 2 ;;
        --keep) KEEP_NAMES+=("${2:-}"); shift 2 ;;
        --simulators) DO_SIMULATORS=true; shift ;;
        --derived-data) DO_DERIVED_DATA=true; shift ;;
        --device-support) DO_DEVICE_SUPPORT=true; shift ;;
        --spm-cache) DO_SPM_CACHE=true; shift ;;
        --compiler-caches) DO_COMPILER_CACHES=true; shift ;;
        --documentation-cache) DO_DOCUMENTATION=true; shift ;;
        --xcode-logs) DO_XCODE_LOGS=true; shift ;;
        --all) DO_SIMULATORS=true; DO_DERIVED_DATA=true; DO_DEVICE_SUPPORT=true
               DO_SPM_CACHE=true; DO_COMPILER_CACHES=true
               DO_DOCUMENTATION=true; DO_XCODE_LOGS=true; shift ;;
        --history) SHOW_HISTORY=true; shift ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

case "$DAYS" in ''|*[!0-9]*) echo "❌ --days needs a whole number"; exit 1 ;; esac

if [ "$SHOW_HISTORY" = true ]; then
    echo "Log file: $LOG_FILE"
    [ -f "$LOG_FILE" ] && tail -n 50 "$LOG_FILE" || echo "(no log yet)"
    exit 0
fi

# No step chosen: run the three that are safe to repeat.
if [ "$DO_SIMULATORS$DO_DERIVED_DATA$DO_DEVICE_SUPPORT$DO_SPM_CACHE$DO_COMPILER_CACHES$DO_DOCUMENTATION$DO_XCODE_LOGS" = "falsefalsefalsefalsefalsefalsefalse" ]; then
    DO_SIMULATORS=true; DO_DERIVED_DATA=true; DO_DEVICE_SUPPORT=true
fi

# How this run behaves. Deleting always needs a choice or an explicit --apply.
if [ "$LIST_ONLY" = true ]; then MODE="dry-run"
elif [ -n "${BB_ONLY_FILE+set}" ] && [ "$APPLY" != true ]; then MODE="dry-run"
elif [ "$CHOOSE" = true ]; then MODE="interactive"
elif [ "$APPLY" = true ]; then MODE="apply"
elif [ -t 0 ]; then MODE="interactive"
else MODE="dry-run"
fi

if [ "$MODE" = "apply" ] && [ "$ASSUME_YES" != true ] && [ ! -t 0 ]; then
    echo "❌ --apply needs a terminal to ask first. Add --yes to skip the question."
    exit 1
fi

# We do not delete anything we cannot write down, so the log must be writable.
if ! mkdir -p "$LOG_DIR" || ! touch "$LOG_FILE"; then
    echo "❌ Cannot write the log file: $LOG_FILE"
    exit 1
fi

PLAN_FILE="$(mktemp)"
trap 'rm -f "$PLAN_FILE"' EXIT

# One line per operation: time, run id, mode, then key=value pairs.
log() {
    printf '%s run=%s mode=%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$RUN_ID" "$MODE" "$*" >> "$LOG_FILE"
}

size_kb() { du -sk -- "$1" 2>/dev/null | cut -f1; }

human() {
    awk -v k="${1:-0}" 'BEGIN {
        if (k >= 1048576) printf "%.1fG", k / 1048576
        else if (k >= 1024) printf "%.0fM", k / 1024
        else printf "%dK", k
    }'
}

free_kb() { df -k / | awk 'NR == 2 { print $4 }'; }

# Newest change time inside a folder (two levels deep), as epoch seconds.
newest_mtime() {
    find "$1" -maxdepth 2 -exec /usr/bin/stat -f %m {} + 2>/dev/null | sort -nr | head -1
}

age_days() { echo $(( (NOW - $1) / 86400 )); }

is_kept() {
    local n
    for n in ${KEEP_NAMES[@]+"${KEEP_NAMES[@]}"}; do [ "$n" = "$1" ] && return 0; done
    return 1
}

# A target must be a real item (not a link) directly inside a folder we clean.
is_safe_target() {
    local p="$1" root
    [ -n "$p" ] && [ -e "$p" ] && [ ! -L "$p" ] || return 1
    for root in "${DERIVED_ROOTS[@]}" "${DEVICE_SUPPORT_ROOTS[@]}" "$SPM_CACHE" "$DOC_CACHE" "$XCODE_LOGS"; do
        case "$p" in "$root"/?*) return 0 ;; esac
    done
    return 1
}

xcode_is_running() {
    [ "${BB_SKIP_PROCESS_CHECK:-}" = "1" ] && return 1
    pgrep -x Xcode >/dev/null 2>&1 || pgrep -x xcodebuild >/dev/null 2>&1 || pgrep -x swift-build >/dev/null 2>&1
}

# Record one thing that could be removed. Nothing is deleted while planning.
# Fields: step, kind, size_kb, age_days, reason, label (shown), target (path or simulator id)
add_candidate() {
    local step="$1" kind="$2" size="$3" age="$4" reason="$5" label="$6" target="$7"
    N_PLAN=$((N_PLAN + 1)); PLAN_KB=$((PLAN_KB + size))
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$N_PLAN" "$step" "$kind" "$size" "$age" "$reason" "$label" "$target" >> "$PLAN_FILE"
    log "action=DELETE kind=$kind status=planned item=$N_PLAN size_kb=$size age_days=$age reason=$reason name=\"$label\" target=\"$target\""
}

# A folder is a candidate only if it passes the safety check.
add_path_candidate() {
    local step="$1" path="$2" reason="$3" age="${4:--}"
    if ! is_safe_target "$path"; then
        log "action=SKIP kind=$step status=unsafe-target target=\"$path\""
        return
    fi
    add_candidate "$step" "$step" "$(size_kb "$path")" "$age" "$reason" "$(basename "$path")" "$path"
}

# The developer folder of every installed Xcode, one per line, the selected one first.
# An empty line means: no full Xcode was found, so use whatever xcrun picks.
xcode_developer_dirs() {
    if [ -n "${BB_XCODE_DIRS+set}" ]; then printf '%s\n' "$BB_XCODE_DIRS" | tr ':' '\n'; return; fi
    local found app
    found="$({
        xcode-select -p 2>/dev/null
        for app in /Applications/Xcode*.app "$HOME"/Applications/Xcode*.app; do echo "$app/Contents/Developer"; done
        mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" 2>/dev/null | sed 's|$|/Contents/Developer|'
    } | awk '/\.app\/Contents\/Developer$/ && !seen[$0]++' | while IFS= read -r app; do [ -d "$app" ] && echo "$app"; done)"
    printf '%s\n' "$found"
}

plan_simulators() {
    log "action=STEP name=simulators status=planning days=$DAYS"
    command -v xcrun >/dev/null 2>&1 || { log "action=STEP name=simulators status=skipped reason=no-xcrun"; return; }
    local udid name state avail runtime dir last age reason dev out tmp files=() silent=0 n=0
    tmp="$(mktemp -d)"
    # Ask every installed Xcode. A simulator that any one of them can run is still usable.
    while IFS= read -r dev; do
        out="$tmp/$n.json"; n=$((n + 1))
        if [ -n "$dev" ]; then DEVELOPER_DIR="$dev" xcrun simctl list devices -j > "$out" 2>/dev/null
        else xcrun simctl list devices -j > "$out" 2>/dev/null; fi
        if [ $? -eq 0 ] && [ -s "$out" ]; then
            files+=("$out"); [ -n "$SIMCTL_DIR" ] || SIMCTL_DIR="$dev"
            log "action=STEP name=simulators status=listed xcode=\"${dev:-selected}\""
        else
            silent=$((silent + 1))
            log "action=STEP name=simulators status=no-answer xcode=\"${dev:-selected}\""
        fi
    done < <(xcode_developer_dirs)
    [ "${#files[@]}" -gt 0 ] || { rm -rf "$tmp"; log "action=STEP name=simulators status=skipped reason=no-simulator-list"; return; }
    [ "$n" -gt 1 ] && echo "Simulators checked against $n installed Xcode copies."
    while IFS=$'\t' read -r udid name state avail runtime; do
        dir="$SIM_DEVICES/$udid"
        if is_kept "$name"; then
            log "action=KEEP kind=simulator reason=protected name=\"$name\" udid=$udid runtime=$runtime"
            continue
        fi
        if [ "$state" != "Shutdown" ]; then
            log "action=KEEP kind=simulator reason=state-$state name=\"$name\" udid=$udid runtime=$runtime"
            continue
        fi
        [ -d "$dir" ] || { log "action=KEEP kind=simulator reason=no-data-folder name=\"$name\" udid=$udid"; continue; }
        # The full path matters: GNU stat, if it is first on PATH, reads -f differently.
        last="$(/usr/bin/stat -f %m "$dir/data/Library/Preferences" 2>/dev/null || /usr/bin/stat -f %m "$dir" 2>/dev/null)"
        case "$last" in ''|*[!0-9]*) log "action=KEEP kind=simulator reason=unknown-age name=\"$name\" udid=$udid"; continue ;; esac
        age="$(age_days "$last")"
        # If one copy did not answer, it may be the one that can run this simulator.
        [ "$silent" -gt 0 ] && avail=1
        # Recently used simulators stay, even when no runtime can run them right now.
        if [ "$age" -le "$DAYS" ]; then
            log "action=KEEP kind=simulator reason=used-${age}d-ago name=\"$name\" udid=$udid runtime=$runtime"
            continue
        fi
        reason="unused-${age}d"; [ "$avail" = "0" ] && reason="runtime-removed-unused-${age}d"
        add_candidate simulators simulator "$(size_kb "$dir")" "$age" "$reason" "$name [$runtime]" "$udid"
    done < <(python3 -I -c '
import json, sys
found = {}
for path in sys.argv[1:]:
    with open(path) as handle:
        for runtime, devices in json.load(handle)["devices"].items():
            for d in devices:
                row = found.setdefault(d["udid"], [d["udid"], d["name"], d["state"], "0", runtime.rsplit(".", 1)[-1]])
                if d.get("isAvailable"):
                    row[3] = "1"
                if d["state"] != "Shutdown":
                    row[2] = d["state"]
for row in found.values():
    print("\t".join(row))
' "${files[@]}")
    rm -rf "$tmp"
}

plan_derived_data() {
    local root
    for root in "${DERIVED_ROOTS[@]}"; do plan_derived_data_in "$root"; done
}

plan_derived_data_in() {
    local root="$1"
    log "action=STEP name=derived-data status=planning days=$DAYS folder=\"$root\""
    [ -d "$root" ] || { log "action=STEP name=derived-data status=skipped reason=no-folder folder=\"$root\""; return; }
    local d base mtime age
    for d in "$root"/*/; do
        d="${d%/}"; [ -d "$d" ] || continue
        base="$(basename "$d")"
        # Project folders are named <Name>-<28 letters>. The module caches are not.
        echo "$base" | grep -E '^.+-[a-z]{28}$' >/dev/null || continue
        mtime="$(newest_mtime "$d")"; age="$(age_days "${mtime:-0}")"
        # Folders with the same name can belong to different worktrees or clones, so age alone decides.
        if [ "$age" -gt "$DAYS" ]; then
            add_path_candidate derived-data "$d" "unused-${age}d" "$age"
        else
            log "action=KEEP kind=derived-data reason=used-${age}d-ago target=\"$d\""
        fi
    done
}

plan_compiler_caches() {
    log "action=STEP name=compiler-caches status=planning"
    local name root
    for root in "${DERIVED_ROOTS[@]}"; do
        for name in ModuleCache.noindex SDKExplicitPrecompiledModules SDKStatCaches.noindex SymbolCache.noindex CompilationCache.noindex; do
            [ -d "$root/$name" ] && add_path_candidate compiler-caches "$root/$name" "rebuilt-on-next-build"
        done
    done
}

# Zero-padded version, so "26.10" sorts after "26.9".
version_key() { echo "$1" | awk -F. '{ printf "%05d%05d%05d", $1, $2, $3 }'; }

plan_device_support() {
    local root
    for root in "${DEVICE_SUPPORT_ROOTS[@]}"; do plan_device_support_in "$root"; done
}

plan_device_support_in() {
    local root="$1"
    log "action=STEP name=device-support status=planning folder=\"$root\""
    [ -d "$root" ] || { log "action=STEP name=device-support status=skipped reason=no-folder folder=\"$root\""; return; }
    local entries="" d name model version key prev=""
    for d in "$root"/*/; do
        d="${d%/}"; [ -d "$d" ] || continue
        name="$(basename "$d")"; model="${name%% *}"; version="$(echo "$name" | awk '{print $2}')"
        key="$(version_key "$version")"
        entries="$entries$model"$'\t'"$key"$'\t'"$d"$'\n'
    done
    [ -n "$entries" ] || return
    while IFS=$'\t' read -r model key d; do
        if [ "$model" = "$prev" ]; then
            add_path_candidate device-support "$d" "older-os-version"
        else
            prev="$model"
            log "action=KEEP kind=device-support reason=newest-os-version target=\"$d\""
        fi
    done < <(printf '%s' "$entries" | sort -t$'\t' -k1,1 -k2,2r)
}

plan_spm_cache() {
    log "action=STEP name=spm-cache status=planning"
    [ -d "$SPM_CACHE" ] || { log "action=STEP name=spm-cache status=skipped reason=no-folder"; return; }
    local item
    for item in "$SPM_CACHE"/*; do
        [ -e "$item" ] && add_path_candidate spm-cache "$item" "downloaded-again-when-needed"
    done
}

# The first word of a name that is a version number, such as 11.3 in "iOS Device Logs 11.3.db".
version_in() {
    local word words
    IFS=' ' read -ra words <<< "${1%.db}"
    for word in ${words[@]+"${words[@]}"}; do
        [[ "$word" =~ ^[0-9]+(\.[0-9]+)*$ ]] && { echo "$word"; return 0; }
    done
    return 1
}

# Offers what belongs to an older Xcode version and was not used for DAYS. Everything of the
# newest version stays. Reads lines of: version key, version, path.
plan_older_versions() {
    local step="$1" title="$2" newest="" key version path file mtime latest age size
    while IFS=$'\t' read -r key version path; do
        [ -n "$newest" ] || newest="$key"
        if [ "$key" = "$newest" ]; then
            log "action=KEEP kind=$step reason=newest-xcode-version target=\"$path\""; continue
        fi
        if ! is_safe_target "$path"; then
            log "action=SKIP kind=$step status=unsafe-target target=\"$path\""; continue
        fi
        latest=0; size=0
        for file in "$path" "$path"-wal "$path"-shm "$path"-journal; do
            [ -e "$file" ] || continue
            mtime="$(newest_mtime "$file")"; size=$((size + $(size_kb "$file")))
            [ "${mtime:-$NOW}" -gt "$latest" ] && latest="${mtime:-$NOW}"
        done
        age="$(age_days "$latest")"
        if [ "$age" -le "$DAYS" ]; then
            log "action=KEEP kind=$step reason=used-${age}d-ago target=\"$path\""; continue
        fi
        add_candidate "$step" "$step" "$size" "$age" "older-version-unused-${age}d" "$title $version" "$path"
    done < <(sort -t$'\t' -k1,1r -k3,3)
}

# Xcode keeps DocumentationCache/<cache version>/<Xcode version>. Any other name in there stays.
documentation_versions() {
    local d version
    for d in "$DOC_CACHE"/*/*/; do
        d="${d%/}"; [ -d "$d" ] && [ ! -L "$(dirname "$d")" ] || continue
        version="$(basename "$d")"
        [ "$(version_in "$version")" = "$version" ] || continue
        printf '%s\t%s\t%s\n' "$(version_key "$version")" "$version" "$d"
    done
}

# One log database per Xcode version. Names without a version stay.
xcode_log_versions() {
    local f main version
    for f in "$XCODE_LOGS"/*; do
        [ -e "$f" ] || continue
        # The files beside a database are part of it, and listed alone only when it is gone.
        main="$f"
        case "$f" in *-wal|*-shm|*-journal) main="${f%-*}"; [ ! -e "$main" ] || continue ;; esac
        version="$(version_in "$(basename "$main")")" || continue
        printf '%s\t%s\t%s\n' "$(version_key "$version")" "$version" "$f"
    done
}

plan_documentation() {
    log "action=STEP name=documentation-cache status=planning days=$DAYS"
    [ -d "$DOC_CACHE" ] || { log "action=STEP name=documentation-cache status=skipped reason=no-folder"; return; }
    plan_older_versions documentation-cache "Documentation for Xcode" < <(documentation_versions)
}

plan_xcode_logs() {
    log "action=STEP name=xcode-logs status=planning days=$DAYS"
    [ -d "$XCODE_LOGS" ] || { log "action=STEP name=xcode-logs status=skipped reason=no-folder"; return; }
    plan_older_versions xcode-logs "Device logs of Xcode" < <(xcode_log_versions)
}

step_title() {
    case "$1" in
        simulators) echo "📱 Simulators (unused for $DAYS days)" ;;
        derived-data) echo "🗂  DerivedData (not used for $DAYS days)" ;;
        compiler-caches) echo "⚙️  Compiler caches inside DerivedData" ;;
        device-support) echo "📲 Device symbols (older system versions of the same device)" ;;
        documentation-cache) echo "📚 Documentation of older Xcode versions (not used for $DAYS days)" ;;
        xcode-logs) echo "📄 Device logs of older Xcode versions (not used for $DAYS days)" ;;
        spm-cache) echo "📦 Swift package downloads (fetched again on the next build)" ;;
    esac
}

show_plan() {
    local prev="" n step kind size age reason label target
    while IFS=$'\t' read -r n step kind size age reason label target; do
        if [ "$step" != "$prev" ]; then
            echo ""; step_title "$step"; prev="$step"
        fi
        printf '  %3s)  %7s  %s  (%s)\n' "$n" "$(human "$size")" "$label" "$reason"
    done < "$PLAN_FILE"
    echo ""
}

# Turn what the user typed into the SELECTED list. Returns 1 if it makes no sense.
parse_selection() {
    local input toks tok lo hi i found sel=","
    input="$(echo "$1" | tr 'A-Z' 'a-z' | tr -d ' ')"
    SELECTED=","
    case "$input" in ''|n|no|none|q|quit) return 0 ;; esac
    IFS=',' read -ra toks <<< "$input"
    for tok in "${toks[@]}"; do
        case "$tok" in
            a|all) for ((i = 1; i <= N_PLAN; i++)); do sel="$sel$i,"; done ;;
            simulators|derived-data|device-support|spm-cache|compiler-caches|documentation-cache|xcode-logs)
                found="$(awk -F'\t' -v s="$tok" '$2 == s { printf "%s,", $1 }' "$PLAN_FILE")"
                [ -n "$found" ] || { echo "Nothing to remove in step: $tok"; return 1; }
                sel="$sel$found" ;;
            [0-9]*-[0-9]*)
                lo="${tok%-*}"; hi="${tok#*-}"
                case "$lo$hi" in *[!0-9]*) echo "Not understood: $tok"; return 1 ;; esac
                if [ "$lo" -lt 1 ] || [ "$hi" -gt "$N_PLAN" ] || [ "$lo" -gt "$hi" ]; then
                    echo "Out of range (1-$N_PLAN): $tok"; return 1
                fi
                for ((i = lo; i <= hi; i++)); do sel="$sel$i,"; done ;;
            *[!0-9]*|'') echo "Not understood: $tok"; return 1 ;;
            *)
                if [ "$tok" -lt 1 ] || [ "$tok" -gt "$N_PLAN" ]; then
                    echo "Out of range (1-$N_PLAN): $tok"; return 1
                fi
                sel="$sel$tok," ;;
        esac
    done
    SELECTED="$sel"
}

is_selected() { case "$SELECTED" in *",$1,"*) return 0 ;; esac; return 1; }

selected_kb() {
    local n step kind size rest total=0
    while IFS=$'\t' read -r n step kind size rest; do
        is_selected "$n" && total=$((total + size))
    done < "$PLAN_FILE"
    echo "$total"
}

count_selected() { echo "$SELECTED" | tr -cd ',' | awk '{ print (length($0) > 1) ? length($0) - 1 : 0 }'; }

ask() {
    local answer=""
    printf '%s' "$1"
    read -r answer || answer=""
    # A piped answer is not echoed by a terminal, so end the line ourselves.
    [ -t 0 ] || echo ""
    REPLY_TEXT="$answer"
}

choose_items() {
    local input
    while true; do
        ask "Choose what to remove: all, none, numbers (1,3,5-8) or a step name > "
        input="$REPLY_TEXT"
        if parse_selection "$input"; then
            log "action=SELECTION status=chosen input=\"$input\" selected=$(count_selected)"
            return 0
        fi
        # When the input has ended (a pipe), asking again would loop forever.
        [ -t 0 ] || { SELECTED=","; log "action=SELECTION status=invalid input=\"$input\""; return 0; }
    done
}

confirm() {
    [ "$ASSUME_YES" = true ] && return 0
    ask "$1 [y/N] > "
    case "$REPLY_TEXT" in y|Y|yes|YES) return 0 ;; esac
    return 1
}

# Delete one planned item and log every stage of it.
execute_item() {
    local n="$1" step="$2" kind="$3" size="$4" age="$5" reason="$6" label="$7" target="$8" rc
    log "action=DELETE kind=$kind status=started item=$n size_kb=$size age_days=$age reason=$reason name=\"$label\" target=\"$target\""
    if [ "$kind" = "simulator" ]; then
        if [ -n "$SIMCTL_DIR" ]; then DEVELOPER_DIR="$SIMCTL_DIR" xcrun simctl delete "$target" >/dev/null 2>&1; rc=$?
        else xcrun simctl delete "$target" >/dev/null 2>&1; rc=$?; fi
    else
        if ! is_safe_target "$target"; then
            log "action=DELETE kind=$kind status=failed item=$n reason=unsafe-target target=\"$target\""
            echo "  ⚠️  skipped (unsafe target): $label"; N_FAILED=$((N_FAILED + 1)); return
        fi
        rm -rf -- "$target"; rc=$?
        [ $rc -eq 0 ] && [ -e "$target" ] && rc=1
        # A log database goes together with the files SQLite keeps beside it.
        if [ $rc -eq 0 ] && [ "$kind" = "xcode-logs" ]; then
            rm -f -- "$target"-wal "$target"-shm "$target"-journal || rc=1
        fi
    fi
    if [ $rc -eq 0 ]; then
        log "action=DELETE kind=$kind status=ok item=$n size_kb=$size name=\"$label\" target=\"$target\""
        history_record "${BB_SESSION:-$RUN_ID}" "$kind" "$size" "$label"
        echo "  removed $(human "$size")  $label"
        N_DONE=$((N_DONE + 1)); DONE_KB=$((DONE_KB + size))
    else
        log "action=DELETE kind=$kind status=failed item=$n rc=$rc name=\"$label\" target=\"$target\""
        echo "  ❌ failed (rc=$rc): $label"
        N_FAILED=$((N_FAILED + 1))
    fi
}

execute_selected() {
    local n step kind size age reason label target busy=false
    xcode_is_running && busy=true
    while IFS=$'\t' read -r n step kind size age reason label target; do
        if ! is_selected "$n"; then
            log "action=DELETE kind=$kind status=declined item=$n name=\"$label\" target=\"$target\""
            continue
        fi
        if [ "$busy" = true ] && [ "$kind" != "simulator" ]; then
            log "action=DELETE kind=$kind status=blocked item=$n reason=xcode-running name=\"$label\" target=\"$target\""
            echo "  ⏭️  skipped (Xcode or a build is running): $label"
            continue
        fi
        execute_item "$n" "$step" "$kind" "$size" "$age" "$reason" "$label" "$target"
    done < "$PLAN_FILE"
}

# For the app's "choose what to clean" screen: one line per candidate, nothing removed.
#   ITEM, kind, size in KB, reason, label, detail, id
# DerivedData is named after the project, with the project's path as the detail.
list_items() {
    local n step kind size age reason label target detail
    while IFS=$'\t' read -r n step kind size age reason label target; do
        detail="$target"
        if [ "$kind" = "derived-data" ]; then
            detail="$(plutil -extract WorkspacePath raw "$target/info.plist" 2>/dev/null)" || detail="$target"
            label="${label%-*}"
        fi
        printf 'ITEM\t%s\t%s\t%s\t%s\t%s\t%s\n' "$kind" "$size" "$reason" "$label" "$detail" "$target"
    done < "$PLAN_FILE"
}

# Selects only the ids in BB_ONLY_FILE, one per line. A missing or empty file selects nothing.
select_chosen() {
    local n step kind size age reason label target
    SELECTED=","
    while IFS=$'\t' read -r n step kind size age reason label target; do
        if grep -Fxq -e "$target" "$BB_ONLY_FILE" 2>/dev/null; then SELECTED="$SELECTED$n,"; fi
    done < "$PLAN_FILE"
}

[ -z "${BB_LIST_ITEMS:-}" ] || MODE="dry-run"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🧹 BuildBroom Xcode Cleanup ($MODE)"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "Log: $LOG_FILE"

FREE_BEFORE="$(free_kb)"
log "action=RUN status=started days=$DAYS args=\"$ARGS\" xcode=\"$(xcodebuild -version 2>/dev/null | head -1)\" free_kb=$FREE_BEFORE"

[ "$DO_SIMULATORS" = true ] && plan_simulators
[ "$DO_DERIVED_DATA" = true ] && plan_derived_data
[ "$DO_COMPILER_CACHES" = true ] && plan_compiler_caches
[ "$DO_DEVICE_SUPPORT" = true ] && plan_device_support
[ "$DO_SPM_CACHE" = true ] && plan_spm_cache
[ "$DO_DOCUMENTATION" = true ] && plan_documentation
[ "$DO_XCODE_LOGS" = true ] && plan_xcode_logs

if [ -n "${BB_LIST_ITEMS:-}" ]; then
    xcode_is_running && echo "ℹ️  Xcode or a build is running: until you quit it, only simulators can be removed."
    list_items
    log "action=RUN status=finished items=0 failed=0 planned=$N_PLAN planned_kb=$PLAN_KB"
    exit 0
fi

if [ "$N_PLAN" -eq 0 ]; then
    log "action=RUN status=finished items=0 failed=0 total_kb=0"
    echo ""; echo "✅ Nothing to clean up."
    exit 0
fi

show_plan
echo "Found $N_PLAN items, about $(human "$PLAN_KB")."

case "$MODE" in
    dry-run)
        log "action=RUN status=finished items=0 failed=0 planned=$N_PLAN planned_kb=$PLAN_KB"
        echo "ℹ️  Nothing was deleted. Run in a terminal to choose items, or add --apply."
        echo "Log: $LOG_FILE"
        exit 0 ;;
    apply)
        if [ -n "${BB_ONLY_FILE+set}" ]; then select_chosen; else parse_selection all; fi
        echo ""
        confirm "Delete $(count_selected) items (about $(human "$(selected_kb)"))?" || SELECTED="," ;;
    interactive)
        echo ""
        choose_items
        if [ "$(count_selected)" -gt 0 ]; then
            echo ""
            confirm "Delete $(count_selected) selected items (about $(human "$(selected_kb)"))?" || SELECTED=","
        fi ;;
esac

if [ "$(count_selected)" -eq 0 ]; then
    log "action=RUN status=finished items=0 failed=0 reason=nothing-selected planned=$N_PLAN"
    echo "Cancelled. Nothing was deleted."
    echo "Log: $LOG_FILE"
    exit 0
fi

echo ""
execute_selected

FREE_AFTER="$(free_kb)"
log "action=RUN status=finished items=$N_DONE failed=$N_FAILED total_kb=$DONE_KB planned=$N_PLAN free_before_kb=$FREE_BEFORE free_after_kb=$FREE_AFTER"
echo ""
echo "✅ Removed $N_DONE items, about $(human "$DONE_KB"). Failed: $N_FAILED."
echo "Log: $LOG_FILE"
[ "$N_FAILED" -eq 0 ]
