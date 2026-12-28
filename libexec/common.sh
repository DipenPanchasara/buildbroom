# Shared by the platform cleanups (android.sh, flutter.sh): the list, the question and the removal.
# Set LOG_FILE before loading. Load with: source common.sh
# shellcheck shell=bash

# shellcheck source=libexec/history.sh
source "$(dirname "${BASH_SOURCE[0]}")/history.sh"

RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
NOW="$(date +%s)"
N_PLAN=0; PLAN_KB=0; FAILED=0; DONE=0; DONE_KB=0

# We do not delete anything we cannot write down, so the log must be writable.
if ! mkdir -p "$(dirname "$LOG_FILE")" || ! touch "$LOG_FILE"; then echo "❌ Cannot write the log file: $LOG_FILE"; exit 1; fi
log() { printf '%s run=%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$RUN_ID" "$*" >> "$LOG_FILE"; }

PLAN_FILE="$(mktemp)"
trap 'rm -f "$PLAN_FILE"' EXIT

size_kb() { du -sk -- "$1" 2>/dev/null | cut -f1; }
human() {
    awk -v k="${1:-0}" 'BEGIN {
        if (k >= 1048576) printf "%.1fG", k / 1048576
        else if (k >= 1024) printf "%.0fM", k / 1024
        else printf "%dK", k
    }'
}
# Days since anything changed inside a folder (three levels deep).
idle_days() {
    local newest
    newest="$(find "$1" -maxdepth 3 -exec /usr/bin/stat -f %m {} + 2>/dev/null | sort -nr | head -1)"
    echo $(( (NOW - ${newest:-$NOW}) / 86400 ))
}

# A folder we delete from must be a full path well below the top, never empty or the home folder itself.
usable_dir() {
    case "$1" in ''|/|"$HOME"|"$HOME/") return 1 ;; /*/*) return 0 ;; esac
    return 1
}

# A file changed within DAYS, not counting what tools generate.
worked_on_recently() {
    local recent
    recent="$(find "$1" \( -name build -o -name .dart_tool -o -name .git -o -name Pods -o -name .gradle -o -name .cxx -o -name .expo \
        -o -name .symlinks -o -name node_modules \) -prune -o -type f ! -name .DS_Store -mtime "-$((DAYS + 1))" -print 2>/dev/null | head -n 1)"
    [ -n "$recent" ]
}

# Every file of one name under the comma separated folders, four levels deep, outside generated folders.
find_project_files() {
    local folders=() folder
    IFS=',' read -r -a folders <<< "$1"
    for folder in ${folders[@]+"${folders[@]}"}; do
        # shellcheck disable=SC2088  # a literal ~ typed into the settings is matched here
        case "$folder" in ("~/"*) folder="$HOME/${folder#\~/}" ;; esac
        folder="${folder%/}"
        [ -d "$folder" ] || { echo "⚠️  Folder not found: $folder" >&2; continue; }
        find "$folder" -maxdepth 5 \( -name build -o -name node_modules -o -name Pods -o -name Library -o -name '.?*' \) -prune \
            -o -name "$2" -print 2>/dev/null
    done | sort -u
}

# True when git tracks anything at this path inside the project.
tracked_by_git() { [ -n "$(git -C "$1" ls-files -- "$2" 2>/dev/null | head -n 1)" ]; }

# kind, path, reason, label. Only a real folder (not a link) is ever listed.
add() {
    local kind="$1" path="$2" reason="$3" label="${4:-}" size
    [ -d "$path" ] && [ ! -L "$path" ] || return 0
    size="$(size_kb "$path")"; size="${size:-0}"
    N_PLAN=$((N_PLAN + 1)); PLAN_KB=$((PLAN_KB + size))
    printf '%s\t%s\t%s\t%s\t%s\n' "$kind" "$size" "$reason" "${label:-$(basename "$path")}" "$path" >> "$PLAN_FILE"
    log "action=DELETE kind=$kind status=planned size_kb=$size reason=$reason target=\"$path\""
}

# Removes everything listed. A script may define after_removal <kind> <path>.
remove_planned() {
    local kind size reason label path
    while IFS=$'\t' read -r kind size reason label path; do
        log "action=DELETE kind=$kind status=started target=\"$path\""
        if [ -L "$path" ] || ! rm -rf -- "$path" || [ -e "$path" ]; then
            log "action=DELETE kind=$kind status=failed target=\"$path\""
            echo "  ❌ failed: $label"; FAILED=$((FAILED + 1)); continue
        fi
        if declare -F after_removal >/dev/null; then after_removal "$kind" "$path"; fi
        log "action=DELETE kind=$kind status=ok size_kb=$size target=\"$path\""
        history_record "${BB_SESSION:-$RUN_ID}" "$kind" "$size" "$label"
        echo "  removed $(human "$size")  $label"; DONE=$((DONE + 1)); DONE_KB=$((DONE_KB + size))
    done < "$PLAN_FILE"
}

# For the app's "choose what to clean" screen. BB_LIST_ITEMS prints one line per candidate
# and removes nothing:  ITEM, kind, size in KB, reason, label, detail, id
list_items() {
    local kind size reason label path
    while IFS=$'\t' read -r kind size reason label path; do
        printf 'ITEM\t%s\t%s\t%s\t%s\t%s\t%s\n' "$kind" "$size" "$reason" "$label" "$path" "$path"
    done < "$PLAN_FILE"
}

# BB_ONLY_FILE holds the chosen ids, one per line. The plan is made again with every rule,
# then cut down to those ids. A missing or empty file chooses nothing.
keep_chosen() {
    local chosen
    chosen="$(mktemp)"
    awk -F'\t' 'FILENAME == ARGV[1] { want[$0] = 1; next } ($5 in want)' "$BB_ONLY_FILE" "$PLAN_FILE" > "$chosen" 2>/dev/null || : > "$chosen"
    mv "$chosen" "$PLAN_FILE"
    N_PLAN="$(awk 'END { print NR }' "$PLAN_FILE")"
    PLAN_KB="$(awk -F'\t' '{ n += $2 } END { print n + 0 }' "$PLAN_FILE")"
}

# Shows the list, then removes it when allowed. Needs LIST_ONLY, APPLY and ASSUME_YES.
finish_cleanup() {
    local kind size reason label path answer
    if [ -n "${BB_LIST_ITEMS:-}" ]; then list_items; exit 0; fi
    [ -z "${BB_ONLY_FILE+set}" ] || keep_chosen
    if [ "$N_PLAN" -eq 0 ]; then echo "✅ Nothing to clean up."; exit 0; fi
    echo
    while IFS=$'\t' read -r kind size reason label path; do
        printf '  %7s  %-15s %s  (%s)\n' "$(human "$size")" "$kind" "$label" "$reason"
    done < "$PLAN_FILE"
    echo
    echo "Found $N_PLAN items, about $(human "$PLAN_KB")."

    if [ "$LIST_ONLY" = true ] || { [ "$APPLY" != true ] && [ ! -t 0 ]; }; then
        echo "ℹ️  Nothing was deleted. Run in a terminal to be asked, or add --apply --yes."; exit 0
    fi
    if [ "$ASSUME_YES" != true ]; then
        [ -t 0 ] || { echo "❌ --apply needs a terminal to ask first. Add --yes to skip the question."; exit 1; }
        printf 'Delete all %s items? [y/N] > ' "$N_PLAN"
        answer=""; read -r answer || answer=""
        case "$answer" in y|Y|yes|YES) ;; *) echo "Cancelled. Nothing was deleted."; exit 0 ;; esac
    fi

    echo
    remove_planned
    echo
    echo "✅ Removed $DONE items, about $(human "$DONE_KB"). Failed: $FAILED."
    echo "Log: $LOG_FILE"
    [ "$FAILED" -eq 0 ]
}
