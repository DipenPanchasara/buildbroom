#!/bin/bash

# Worktree Cleanup Script
# Finds git worktrees whose branch is already in main, shows them as a list, and
# removes them after asking. Every planned, kept and removed worktree is written
# to its own log file.
#
# Usage:
#   buildbroom worktrees                  # in a terminal: list, then ask
#   buildbroom worktrees --dry-run        # list only, remove nothing
#   buildbroom worktrees --apply          # list, then one question to remove all
#   buildbroom worktrees --apply --yes    # remove all, no questions (automation)
#   buildbroom worktrees --keep "name"    # protect one more worktree folder name
#   buildbroom worktrees --no-fetch       # do not fetch before comparing with main
#   buildbroom worktrees --history        # show the log path and its last lines
#
# Without a terminal (a pipe, a scheduled job) it only lists, unless --apply --yes.
#
# A worktree is removed only when ALL of these are true:
#   - its branch is already in main (nothing would be lost)
#   - commits were made on it here (a worktree you only just created is kept)
#   - it has no changes: no edited, staged or untracked files
#   - it has no ignored files except build output and downloads (a .env is kept)
#   - it is not locked
#   - no running program has it as its working folder (for example an open session)
#
# Never touched: the main checkout, the worktree you run this from, worktrees with a
# detached head, and --keep names. The branch itself is not deleted here; use
# branches.sh for that. Nothing is forced: git itself refuses a worktree that
# is not clean.
#
# Log: ~/Library/Logs/BuildBroom/worktree-cleanup.log (one line per operation).

set -uo pipefail

REMOTE="origin"
APPLY=false
ASSUME_YES=false
LIST_ONLY=false
SHOW_HISTORY=false
FETCH=true
KEEP_NAMES=()

LOG_DIR="${BB_CLEANUP_LOG_DIR:-$HOME/Library/Logs/BuildBroom}"
LOG_FILE="$LOG_DIR/worktree-cleanup.log"
# For the script's own tests: a file with one busy folder per line replaces the lsof lookup.
BUSY_FILE="${BB_BUSY_FOLDERS_FILE:-}"

RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
# shellcheck source=libexec/history.sh
source "$(dirname "${BASH_SOURCE[0]}")/history.sh"
ARGS="$*"
MODE=""
N_PLAN=0
N_DONE=0
N_FAILED=0
PLAN_FILE=""
BUSY_LIST=""
BASE_REF=""
MAIN_DIR=""
HERE_DIR=""

usage() { awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "${BASH_SOURCE[0]}"; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --apply) APPLY=true; shift ;;
        --yes|-y) ASSUME_YES=true; shift ;;
        --dry-run) LIST_ONLY=true; shift ;;
        --keep) KEEP_NAMES+=("${2:-}"); shift 2 ;;
        --no-fetch) FETCH=false; shift ;;
        --history) SHOW_HISTORY=true; shift ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

if [ "$SHOW_HISTORY" = true ]; then
    echo "Log file: $LOG_FILE"
    [ -f "$LOG_FILE" ] && tail -n 50 "$LOG_FILE" || echo "(no log yet)"
    exit 0
fi

if [ "$LIST_ONLY" = true ]; then MODE="dry-run"
elif [ "$APPLY" = true ]; then MODE="apply"
elif [ -t 0 ]; then MODE="interactive"
else MODE="dry-run"
fi

if [ "$MODE" = "apply" ] && [ "$ASSUME_YES" != true ] && [ ! -t 0 ]; then
    echo "❌ --apply needs a terminal to ask first. Add --yes to skip the question."
    exit 1
fi

HERE_DIR="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "❌ Run this inside a git repository."; exit 1; }
cd "$HERE_DIR" || exit 1
if ! git remote get-url "$REMOTE" >/dev/null 2>&1 && [ "$(git remote | wc -l | tr -d ' ')" = "1" ]; then REMOTE="$(git remote)"; fi
# The first worktree git lists is always the main checkout.
MAIN_DIR="$(git worktree list --porcelain | awk '/^worktree / { sub(/^worktree /, ""); print; exit }')"

if ! mkdir -p "$LOG_DIR" || ! touch "$LOG_FILE"; then
    echo "❌ Cannot write the log file: $LOG_FILE"
    exit 1
fi

PLAN_FILE="$(mktemp)"
trap 'rm -f "$PLAN_FILE"' EXIT

log() {
    printf '%s run=%s mode=%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$RUN_ID" "$MODE" "$*" >> "$LOG_FILE"
}

# --- Facts ----------------------------------------------------------------------

find_base() {
    local ref default
    # The remote's own default branch first, so repositories that use master (or another name) work.
    default="$(git symbolic-ref -q "refs/remotes/$REMOTE/HEAD" 2>/dev/null)"
    for ref in ${default:+"$default"} "refs/remotes/$REMOTE/main" "refs/remotes/$REMOTE/master" "refs/heads/main" "refs/heads/master"; do
        if git rev-parse --verify -q "$ref" >/dev/null; then BASE_REF="$ref"; return 0; fi
    done
    return 1
}

# Folders that a running program uses as its working folder, one per line.
load_busy_folders() {
    if [ -n "$BUSY_FILE" ]; then BUSY_LIST="$(cat "$BUSY_FILE" 2>/dev/null)"; return; fi
    command -v lsof >/dev/null 2>&1 || return
    BUSY_LIST="$(lsof -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | sort -u)"
}

is_busy() {
    local dir="$1" line
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        case "$line" in "$dir"|"$dir"/*) return 0 ;; esac
    done <<< "$BUSY_LIST"
    return 1
}

is_kept_name() {
    local base keep
    base="$(basename "$1")"
    for keep in ${KEEP_NAMES[@]+"${KEEP_NAMES[@]}"}; do [ "$base" = "$keep" ] && return 0; done
    return 1
}

# A new branch is "in main" too, so require a commit made on it. No history means keep.
has_own_commits() {
    git reflog show --format=%gs "refs/heads/$1" 2>/dev/null | grep -E '^(commit|cherry-pick|revert|am)' >/dev/null
}

# The first ignored file that a build or a package manager would not recreate.
precious_ignored() {
    git -C "$1" status --porcelain --ignored 2>/dev/null | sed -n 's/^!! //p' | while IFS= read -r path; do
        case "/${path%/}/" in
            */node_modules/*|*/.build/*|*/build/*|*/DerivedData/*|*/Pods/*|*/.swiftpm/*|*/.gradle/*|*/target/*|*/dist/*) ;;
            */.next/*|*/__pycache__/*|*.pyc/|*/.DS_Store/|*/xcuserdata/*) ;;
            *) echo "$path"; break ;;
        esac
    done
}

add_plan() {
    local dir="$1" branch="$2" sha="$3"
    N_PLAN=$((N_PLAN + 1))
    printf '%s\t%s\t%s\t%s\n' "$N_PLAN" "$dir" "$branch" "$sha" >> "$PLAN_FILE"
    log "action=DELETE kind=worktree status=planned item=$N_PLAN branch=\"$branch\" sha=$sha target=\"$dir\""
}

consider() {
    local dir="$1" branch="$2" sha="$3" locked="$4" dirty
    if [ "$dir" = "$MAIN_DIR" ]; then log "action=KEEP kind=worktree reason=main-checkout target=\"$dir\""; return; fi
    if [ "$dir" = "$HERE_DIR" ]; then log "action=KEEP kind=worktree reason=current target=\"$dir\""; return; fi
    if is_kept_name "$dir"; then log "action=KEEP kind=worktree reason=kept-by-name target=\"$dir\""; return; fi
    if [ -z "$branch" ]; then log "action=KEEP kind=worktree reason=detached-head target=\"$dir\" sha=$sha"; return; fi
    if [ "$locked" = true ]; then log "action=KEEP kind=worktree reason=locked target=\"$dir\" branch=\"$branch\""; return; fi
    if [ ! -d "$dir" ]; then log "action=KEEP kind=worktree reason=folder-missing target=\"$dir\" branch=\"$branch\""; return; fi
    if ! git merge-base --is-ancestor "$sha" "$BASE_REF" 2>/dev/null; then
        log "action=KEEP kind=worktree reason=not-in-main target=\"$dir\" branch=\"$branch\" sha=$sha"; return
    fi
    dirty="$(git -C "$dir" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
    if [ "$dirty" != "0" ]; then
        log "action=KEEP kind=worktree reason=has-changes target=\"$dir\" branch=\"$branch\" files=$dirty"; return
    fi
    if ! has_own_commits "$branch"; then log "action=KEEP kind=worktree reason=no-commits-of-its-own target=\"$dir\" branch=\"$branch\""; return; fi
    local ignored
    ignored="$(precious_ignored "$dir")"
    if [ -n "$ignored" ]; then log "action=KEEP kind=worktree reason=has-ignored-files target=\"$dir\" branch=\"$branch\" first=\"$ignored\""; return; fi
    if is_busy "$dir"; then log "action=KEEP kind=worktree reason=in-use target=\"$dir\" branch=\"$branch\""; return; fi
    add_plan "$dir" "$branch" "$sha"
}

plan() {
    local line dir="" branch="" sha="" locked=false
    log "action=STEP name=worktrees status=planning base=$BASE_REF"
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "worktree "*) dir="${line#worktree }"; branch=""; sha=""; locked=false ;;
            "HEAD "*) sha="${line#HEAD }" ;;
            "branch "*) branch="${line#branch refs/heads/}" ;;
            "locked"*) locked=true ;;
            "") [ -n "$dir" ] && consider "$dir" "$branch" "$sha" "$locked"; dir="" ;;
        esac
    done < <(git worktree list --porcelain; echo)
}

# --- Doing the work -------------------------------------------------------------

remove_one() {
    local n="$1" dir="$2" branch="$3" sha="$4" out size
    log "action=DELETE kind=worktree status=started item=$n branch=\"$branch\" sha=$sha target=\"$dir\""
    size="$(du -sk -- "$dir" 2>/dev/null | cut -f1)"
    if out="$(git worktree remove "$dir" 2>&1)"; then
        history_record "${BB_SESSION:-$RUN_ID}" worktree "${size:-0}" "$branch ($dir)"
        N_DONE=$((N_DONE + 1)); log "action=DELETE kind=worktree status=ok item=$n branch=\"$branch\" target=\"$dir\""
        echo "  removed  $branch  ($dir)"
    else
        N_FAILED=$((N_FAILED + 1)); log "action=DELETE kind=worktree status=failed item=$n branch=\"$branch\" target=\"$dir\" error=\"$(echo "$out" | tr '\n' ' ')\""
        echo "  ❌ failed  $branch: $out"
    fi
}

# --- Main -----------------------------------------------------------------------

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🌳 BuildBroom Worktree Cleanup ($MODE)"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "Log: $LOG_FILE"
log "action=RUN status=started args=\"$ARGS\""

if [ "$FETCH" = true ]; then git fetch "$REMOTE" --prune -q 2>/dev/null || log "action=STEP name=fetch status=failed"; fi
if ! find_base; then
    log "action=RUN status=failed reason=no-main"; echo "❌ Cannot find main to compare with."; exit 1
fi
load_busy_folders
plan

# For the app's "choose what to clean" screen (see common.sh): list them, or keep only the chosen folders.
if [ -n "${BB_LIST_ITEMS:-}" ]; then
    while IFS=$'\t' read -r n dir branch sha; do
        size="$(du -sk -- "$dir" 2>/dev/null | cut -f1)"
        printf 'ITEM\tworktree\t%s\tmerged-and-clean\t%s\t%s\t%s\n' "${size:-0}" "$branch" "$dir" "$dir"
    done < "$PLAN_FILE"
    log "action=RUN status=finished planned=$N_PLAN removed=0 failed=0"
    exit 0
fi
if [ -n "${BB_ONLY_FILE+set}" ]; then
    chosen="$(mktemp)"
    awk -F'\t' 'FILENAME == ARGV[1] { want[$0] = 1; next } ($2 in want)' "$BB_ONLY_FILE" "$PLAN_FILE" > "$chosen" 2>/dev/null || : > "$chosen"
    mv "$chosen" "$PLAN_FILE"
    N_PLAN="$(awk 'END { print NR }' "$PLAN_FILE")"
    [ "$APPLY" = true ] || MODE="dry-run"
fi

echo
if [ "$N_PLAN" -eq 0 ]; then
    echo "✅ No merged, clean worktrees to remove."
    log "action=RUN status=finished planned=0 removed=0 failed=0"
    exit 0
fi

echo "🌳 Worktrees (branch is in main, no changes, not in use)"
while IFS=$'\t' read -r n dir branch sha; do
    printf '  %3s)  %s  (%s)\n' "$n" "$branch" "$dir"
done < "$PLAN_FILE"
echo
echo "Found $N_PLAN worktrees."

if [ "$MODE" = "dry-run" ]; then
    echo "ℹ️  Nothing was removed. Add --apply to remove them."
    log "action=RUN status=finished planned=$N_PLAN removed=0 failed=0"
    exit 0
fi

if [ "$ASSUME_YES" != true ]; then
    printf 'Remove all %s? [y/N] ' "$N_PLAN"
    read -r answer
    case "$answer" in y|Y|yes) ;; *) echo "Nothing removed."; log "action=RUN status=declined planned=$N_PLAN"; exit 0 ;; esac
fi

while IFS=$'\t' read -r n dir branch sha; do remove_one "$n" "$dir" "$branch" "$sha"; done < "$PLAN_FILE"
git worktree prune
echo
echo "✅ Removed $N_DONE worktrees. Failed: $N_FAILED."
log "action=RUN status=finished planned=$N_PLAN removed=$N_DONE failed=$N_FAILED"
[ "$N_FAILED" -eq 0 ]
