#!/bin/bash

# What BuildBroom removed, run by run.
#
# Usage:
#   buildbroom history              # past runs, newest first, and the total
#   buildbroom history 1            # every item removed by run 1 (the newest)
#   buildbroom history --limit 50   # show more runs (default 20)
#
# Sizes are the sizes of the removed items, measured before removal. macOS may
# report a different change in free space.
#
# Record: ~/Library/Logs/BuildBroom/history.tsv

# The cleanup scripts load this file to write the record. Columns, tab separated:
#   time, run id, kind, size in KB, name
# kind is "run" (name: scheduled or now), "problem" (name: what failed) or what was removed.
history_file() { echo "${BB_CLEANUP_LOG_DIR:-$HOME/Library/Logs/BuildBroom}/history.tsv"; }

history_record() { # run id, kind, size_kb, name
    printf '%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$1" "$2" "${3:-0}" "$(printf '%s' "$4" | tr '\t\n' '  ')" \
        >> "$(history_file)" 2>/dev/null || true
}

[ "${BASH_SOURCE[0]}" = "$0" ] || return 0

set -uo pipefail

LIMIT=20
PICK=""
SESSION=""

while [[ $# -gt 0 ]]; do
    case $1 in
        --limit) LIMIT="${2:-}"; shift 2 ;;
        --last) PICK=1; shift ;;
        --session) SESSION="${2:-}"; shift 2 ;;
        --help|-h) awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "$0"; exit 0 ;;
        *[!0-9]*|'') echo "Unknown option: $1"; exit 1 ;;
        *) PICK="$1"; shift ;;
    esac
done
case "$LIMIT" in ''|*[!0-9]*) echo "❌ --limit needs a whole number"; exit 1 ;; esac

FILE="$(history_file)"

human() {
    awk -v k="${1:-0}" 'BEGIN {
        if (k >= 1048576) printf "%.1fG", k / 1048576
        else if (k >= 1024) printf "%.0fM", k / 1024
        else printf "%dK", k
    }'
}

# One line per run, newest first: time, run id, kind, items, size_kb, breakdown, problems.
summaries() {
    awk -F'\t' '
        function word(kind, n) {
            if (kind == "simulator") return n == 1 ? "simulator" : "simulators"
            if (kind == "derived-data") return n == 1 ? "build folder" : "build folders"
            if (kind == "compiler-caches") return n == 1 ? "compiler cache" : "compiler caches"
            if (kind == "device-support") return n == 1 ? "device symbol folder" : "device symbol folders"
            if (kind == "spm-cache") return n == 1 ? "package download" : "package downloads"
            if (kind == "documentation-cache") return n == 1 ? "documentation cache" : "documentation caches"
            if (kind == "xcode-logs") return n == 1 ? "old Xcode log" : "old Xcode logs"
            if (kind == "worktree") return n == 1 ? "worktree" : "worktrees"
            if (kind == "rn-build") return n == 1 ? "React Native build folder" : "React Native build folders"
            if (kind == "rn-dependencies") return n == 1 ? "dependency folder" : "dependency folders"
            if (kind == "metro-cache") return n == 1 ? "Metro cache" : "Metro caches"
            if (kind == "package-cache") return n == 1 ? "package cache" : "package caches"
            if (kind == "flutter-build") return n == 1 ? "Flutter build folder" : "Flutter build folders"
            if (kind == "pub-cache") return n == 1 ? "pub cache folder" : "pub cache folders"
            if (kind == "gradle-wrapper") return n == 1 ? "Gradle version" : "Gradle versions"
            if (kind == "gradle-cache") return n == 1 ? "Gradle cache" : "Gradle caches"
            if (kind == "studio-cache") return n == 1 ? "Android Studio cache" : "Android Studio caches"
            if (kind == "emulator") return n == 1 ? "emulator" : "emulators"
            if (kind == "system-image") return n == 1 ? "system image" : "system images"
            return n == 1 ? "branch" : "branches"
        }
        NF < 5 { next }
        !($2 in start) { start[$2] = $1; order[++runs] = $2; how[$2] = "by hand" }
        $3 == "run" { how[$2] = $5; next }
        $3 == "problem" { problems[$2] = problems[$2] (problems[$2] == "" ? "" : "; ") $5; next }
        {
            kind = $3 ~ /branch$/ ? "branch" : $3
            if (!(($2, kind) in count)) kinds[$2] = kinds[$2] " " kind
            count[$2, kind]++; items[$2]++; size[$2] += $4
        }
        END {
            for (i = runs; i >= 1; i--) {
                id = order[i]; text = ""
                n = split(kinds[id], list, " ")
                for (j = 1; j <= n; j++) text = text (j > 1 ? ", " : "") count[id, list[j]] " " word(list[j], count[id, list[j]])
                printf "%s\t%s\t%s\t%d\t%d\t%s\t%s\n", start[id], id, how[id], items[id], size[id], (text == "" ? "-" : text), (problems[id] == "" ? "-" : problems[id])
            }
        }' "$FILE"
}

describe() { # items, size_kb, breakdown
    if [ "$1" -eq 0 ]; then echo "nothing removed"; return; fi
    local plural=s; [ "$1" -eq 1 ] && plural=""
    echo "$1 item$plural, about $(human "$2"): $3"
}

details() { # run id
    awk -F'\t' -v id="$1" '$2 == id && $3 != "run" && $3 != "problem"' "$FILE" | while IFS=$'\t' read -r _ _ kind size name; do
        printf '  %7s  %-15s %s\n' "$([ "$size" -gt 0 ] && human "$size" || echo -)" "$kind" "$name"
    done
}

if [ ! -s "$FILE" ]; then
    [ -n "$SESSION" ] || echo "No runs recorded yet."
    exit 0
fi

n=0; total_items=0; total_kb=0; shown=false
while IFS=$'\t' read -r when id how items size breakdown problems; do
    n=$((n + 1)); total_items=$((total_items + items)); total_kb=$((total_kb + size))
    if [ -n "$SESSION" ]; then
        [ "$id" = "$SESSION" ] || continue
        echo "Summary: $(describe "$items" "$size" "$breakdown")"
        details "$id"
        shown=true
        continue
    fi
    if [ -n "$PICK" ]; then
        [ "$n" -eq "$PICK" ] || continue
    elif [ "$n" -gt "$LIMIT" ]; then continue
    fi
    printf '%3s)  %s  %-9s  %s\n' "$n" "$(/bin/date -r "$when" '+%d %b %Y %H:%M')" "$how" "$(describe "$items" "$size" "$breakdown")"
    [ "$problems" = "-" ] || echo "      ⚠️  $problems"
    if [ -n "$PICK" ]; then details "$id"; shown=true; fi
done < <(summaries)

if [ -n "$PICK" ]; then [ "$shown" = true ] || { echo "No run number $PICK."; exit 1; }
elif [ -z "$SESSION" ]; then echo; echo "Total: $total_items items, about $(human "$total_kb"), in $n runs."
fi
