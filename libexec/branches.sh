#!/bin/bash

# Branch Cleanup Script
# Finds local and remote branches whose pull request is merged, shows them as a
# numbered list, lets you choose what to remove, and asks before deleting.
# Every planned, kept, declined and deleted branch is written to its own log file.
#
# Usage:
#   buildbroom branches                  # in a terminal: list, choose, confirm
#   buildbroom branches --dry-run        # list only, delete nothing
#   buildbroom branches --local          # local branches only
#   buildbroom branches --remote         # remote branches only
#   buildbroom branches --keep "release/1.0"   # protect one more branch name
#   buildbroom branches --history        # show the log path and its last lines
#
# A branch is deleted only when you pick it. --apply and --yes never delete the whole list
# on their own, and without a terminal the script only lists.
# --choose reads your choice from standard input even when it is not a terminal.
# For the menu bar app: --list prints one branch per line (scope, name, sha, pull request,
# age in days, tab separated), and --pick <scope>:<name>:<sha> deletes exactly that branch.
#
# At the "Choose" question you can type: all, none, item numbers (1,3,5-8), or a
# step name (local, remote). Mix them with commas, for example: local,12,14-16
#
# A branch is removed only when ALL of these are true:
#   - a merged pull request has this branch as its head
#   - the branch tip is that pull request's last commit, or is already in main
#     (a branch with new commits after the merge is kept)
#   - no open pull request uses it, or is based on it
#
# Never touched: main, master, develop, trunk, staging, production, release and
# release/*, gh-pages, the remote's default branch, the branch you have checked out, branches checked out in another worktree, and --keep names.
# Nothing is force-pushed. A deleted branch can be restored from the sha in the log:
#   git branch <name> <sha>
#
# Needs the GitHub CLI (gh) signed in, to read the pull request states.
#
# Log: ~/Library/Logs/BuildBroom/branch-cleanup.log (one line per operation).

set -uo pipefail

REMOTE="origin"
APPLY=false
ASSUME_YES=false
LIST_ONLY=false
CHOOSE=false
MACHINE_LIST=false
PICKS=$'\n'
SHOW_HISTORY=false
FETCH=true
DO_LOCAL=false
DO_REMOTE=false
# Shared branches are never offered for deletion. Names may use * (release/*).
KEEP_NAMES=(main master develop development trunk staging stage production prod release "release/*" "releases/*" gh-pages)

# The log folder and the pull request table can be replaced for the script's own tests.
LOG_DIR="${BB_CLEANUP_LOG_DIR:-$HOME/Library/Logs/BuildBroom}"
LOG_FILE="$LOG_DIR/branch-cleanup.log"
PR_TABLE="${BB_PR_TSV:-}"

RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
# shellcheck source=libexec/history.sh
source "$(dirname "${BASH_SOURCE[0]}")/history.sh"
ARGS="$*"
MODE=""
SELECTED=","
N_PLAN=0
N_DONE=0
N_FAILED=0
PLAN_FILE=""
PR_FILE=""
CURRENT=""
WORKTREE_BRANCHES=""
DEFAULT_BRANCH=""
BASE_REF=""

usage() { awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "${BASH_SOURCE[0]}"; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --apply) APPLY=true; shift ;;
        --yes|-y) ASSUME_YES=true; shift ;;
        --dry-run) LIST_ONLY=true; shift ;;
        --choose) CHOOSE=true; shift ;;
        --list) MACHINE_LIST=true; LIST_ONLY=true; shift ;;
        --pick) PICKS="$PICKS${2:-}"$'\n'; shift 2 ;;
        --local) DO_LOCAL=true; shift ;;
        --remote) DO_REMOTE=true; shift ;;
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

# No step chosen: do both.
if [ "$DO_LOCAL$DO_REMOTE" = "falsefalse" ]; then DO_LOCAL=true; DO_REMOTE=true; fi

# How this run behaves. Deleting always needs a choice or an explicit --apply.
if [ "$LIST_ONLY" = true ]; then MODE="dry-run"
elif [ "$PICKS" != $'\n' ]; then MODE="picked"
elif [ "$CHOOSE" = true ]; then MODE="interactive"
elif [ -t 0 ]; then MODE="interactive"
else MODE="dry-run"
fi

if [ "$APPLY" = true ] && [ "$MODE" = "dry-run" ] && [ "$LIST_ONLY" != true ]; then
    echo "❌ Branches are deleted only when you pick them. Run this in a terminal."
    exit 1
fi
# With --list, only the rows go to standard output; everything else is a note on standard error.
[ "$MACHINE_LIST" = true ] && exec 3>&1 1>&2

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "❌ Run this inside a git repository."; exit 1; }
cd "$ROOT" || exit 1
# A clone whose only remote has another name is cleaned against that remote.
if ! git remote get-url "$REMOTE" >/dev/null 2>&1 && [ "$(git remote | wc -l | tr -d ' ')" = "1" ]; then REMOTE="$(git remote)"; fi

# We do not delete anything we cannot write down, so the log must be writable.
if ! mkdir -p "$LOG_DIR" || ! touch "$LOG_FILE"; then
    echo "❌ Cannot write the log file: $LOG_FILE"
    exit 1
fi

PLAN_FILE="$(mktemp)"
PR_FILE="$(mktemp)"
trap 'rm -f "$PLAN_FILE" "$PR_FILE"' EXIT

# One line per operation: time, run id, mode, then key=value pairs.
log() {
    printf '%s run=%s mode=%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$RUN_ID" "$MODE" "$*" >> "$LOG_FILE"
}

# --- Facts about the repository -------------------------------------------------

# Pull request table, one line each: number, head branch, state, head sha, base branch.
load_pull_requests() {
    if [ -n "$PR_TABLE" ]; then
        cp "$PR_TABLE" "$PR_FILE" 2>/dev/null && return 0
        log "action=RUN status=failed reason=pr-table-unreadable file=\"$PR_TABLE\""
        echo "❌ Cannot read the pull request table: $PR_TABLE"; return 1
    fi
    if ! command -v gh >/dev/null 2>&1; then
        log "action=RUN status=failed reason=no-gh"
        echo "❌ The GitHub CLI (gh) is needed to read pull request states."; return 1
    fi
    if ! gh pr list --state all --limit 1000 --json number,headRefName,state,headRefOid,baseRefName \
        --jq '.[] | [.number, .headRefName, .state, .headRefOid, .baseRefName] | @tsv' > "$PR_FILE" 2>/dev/null; then
        log "action=RUN status=failed reason=gh-pr-list-failed"
        echo "❌ gh could not list pull requests. Check: gh auth status"; return 1
    fi
}

is_protected() {
    local name="$1" keep
    for keep in "${KEEP_NAMES[@]}"; do
        # Unquoted on purpose: the protected name may be a pattern.
        # shellcheck disable=SC2254
        case "$name" in $keep) return 0 ;; esac
    done
    [ -n "$DEFAULT_BRANCH" ] && [ "$name" = "$DEFAULT_BRANCH" ] && return 0
    return 1
}

# The commit is in the base branch (so its work is already in main).
in_base() { [ -n "$BASE_REF" ] && git merge-base --is-ancestor "$1" "$BASE_REF" 2>/dev/null; }

age_days() {
    local ts
    ts="$(git log -1 --format=%ct "$1" 2>/dev/null)"
    [ -n "$ts" ] && echo $(( ($(date +%s) - ts) / 86400 )) || echo "?"
}

# Sets VERDICT (candidate or keep), REASON and PRNUM for one branch name and tip.
classify() {
    local name="$1" sha="$2" open based hit
    VERDICT="keep"; REASON=""; PRNUM=""
    open="$(awk -F'\t' -v b="$name" '$2 == b && $3 == "OPEN" { print $1; exit }' "$PR_FILE")"
    if [ -n "$open" ]; then REASON="open-pr"; PRNUM="$open"; return; fi
    based="$(awk -F'\t' -v b="$name" '$5 == b && $3 == "OPEN" { print $1; exit }' "$PR_FILE")"
    if [ -n "$based" ]; then REASON="open-pr-based-on-it"; PRNUM="$based"; return; fi
    # Merged pull requests for this name: the one whose last commit is this tip, else the latest.
    hit="$(awk -F'\t' -v b="$name" -v s="$sha" '
        $2 == b && $3 == "MERGED" { last = $1; if ($4 == s) exact = $1 }
        END { if (exact != "") print "exact:" exact; else if (last != "") print "other:" last }' "$PR_FILE")"
    case "$hit" in
        exact:*) VERDICT="candidate"; REASON="pr-merged"; PRNUM="${hit#exact:}" ;;
        other:*)
            PRNUM="${hit#other:}"
            if in_base "$sha"; then VERDICT="candidate"; REASON="pr-merged-tip-in-main"
            else REASON="commits-after-merge"; fi ;;
        *) REASON="no-merged-pr" ;;
    esac
}

# --- Planning -------------------------------------------------------------------

add_plan() {
    local scope="$1" name="$2" sha="$3" reason="$4" pr="$5" age="$6"
    N_PLAN=$((N_PLAN + 1))
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$N_PLAN" "$scope" "$name" "$sha" "$reason" "$pr" "$age" >> "$PLAN_FILE"
    log "action=DELETE kind=$scope-branch status=planned item=$N_PLAN branch=\"$name\" sha=$sha pr=$pr reason=$reason age_days=$age"
}

consider() {
    local scope="$1" name="$2" sha="$3" age
    if is_protected "$name"; then
        log "action=KEEP kind=$scope-branch reason=protected branch=\"$name\" sha=$sha"; return
    fi
    if [ "$scope" = "local" ]; then
        if [ "$name" = "$CURRENT" ]; then
            log "action=KEEP kind=local-branch reason=checked-out branch=\"$name\" sha=$sha"; return
        fi
        case "$WORKTREE_BRANCHES" in *$'\n'"$name"$'\n'*)
            log "action=KEEP kind=local-branch reason=in-worktree branch=\"$name\" sha=$sha"; return ;;
        esac
    fi
    classify "$name" "$sha"
    if [ "$VERDICT" != "candidate" ]; then
        log "action=KEEP kind=$scope-branch reason=$REASON branch=\"$name\" sha=$sha pr=$PRNUM"; return
    fi
    age="$(age_days "$sha")"
    add_plan "$scope" "$name" "$sha" "$REASON" "$PRNUM" "$age"
}

plan_local() {
    local ref sha
    log "action=STEP name=local status=planning"
    while IFS=$'\t' read -r ref sha; do
        [ -n "$ref" ] || continue
        consider "local" "${ref#refs/heads/}" "$sha"
    done < <(git for-each-ref --format='%(refname)%09%(objectname)' refs/heads)
}

plan_remote() {
    local sha ref out
    log "action=STEP name=remote status=planning remote=$REMOTE"
    if ! out="$(git ls-remote --heads "$REMOTE" 2>/dev/null)"; then
        log "action=STEP name=remote status=skipped reason=ls-remote-failed"
        echo "⚠️  Cannot read the remote '$REMOTE'. Remote branches are skipped."; return
    fi
    while IFS=$'\t' read -r sha ref; do
        [ -n "$ref" ] || continue
        # We need the commit locally to compare it with main.
        if ! git cat-file -e "$sha^{commit}" 2>/dev/null; then
            log "action=KEEP kind=remote-branch reason=commit-not-fetched branch=\"${ref#refs/heads/}\" sha=$sha"; continue
        fi
        consider "remote" "${ref#refs/heads/}" "$sha"
    done <<< "$out"
}

# --- Showing, choosing, confirming ----------------------------------------------

step_title() {
    case "$1" in
        local) echo "💻 Local branches (merged pull request)" ;;
        remote) echo "☁️  Remote branches on $REMOTE (merged pull request)" ;;
    esac
}

show_plan() {
    local prev="" n scope name sha reason pr age
    while IFS=$'\t' read -r n scope name sha reason pr age; do
        if [ "$scope" != "$prev" ]; then
            echo ""; step_title "$scope"; prev="$scope"
        fi
        printf '  %3s)  %s  (PR #%s, %s days old, %s)\n' "$n" "$name" "$pr" "$age" "$(echo "$sha" | cut -c1-7)"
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
            local|remote)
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
        ask "Choose what to remove: all, none, numbers (1,3,5-8) or a step name (local, remote) > "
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

# --- Deleting -------------------------------------------------------------------

# Delete one planned branch and log every stage of it.
execute_item() {
    local n="$1" scope="$2" name="$3" sha="$4" reason="$5" pr="$6" age="$7" rc now
    log "action=DELETE kind=$scope-branch status=started item=$n branch=\"$name\" sha=$sha pr=$pr reason=$reason"
    if [ "$scope" = "local" ]; then
        # -D is needed for squash merges. It is safe here: the pull request is merged.
        # Check again right before deleting that the branch has not moved since the list.
        now="$(git rev-parse --verify -q "refs/heads/$name" 2>/dev/null)"
        if [ "$now" != "$sha" ]; then
            log "action=DELETE kind=local-branch status=blocked item=$n reason=branch-moved branch=\"$name\" sha=$sha now=${now:-gone}"
            echo "  ⏭️  skipped (the branch changed since the list): $name"; return
        fi
        git branch -D -- "$name" >/dev/null 2>&1; rc=$?
        [ $rc -eq 0 ] && git show-ref --verify -q "refs/heads/$name" && rc=1
    else
        now="$(git ls-remote --heads "$REMOTE" "refs/heads/$name" 2>/dev/null | cut -f1)"
        if [ "$now" != "$sha" ]; then
            log "action=DELETE kind=remote-branch status=blocked item=$n reason=branch-moved branch=\"$name\" sha=$sha now=${now:-gone}"
            echo "  ⏭️  skipped (the remote branch changed since the list): $name"; return
        fi
        git push "$REMOTE" --delete "refs/heads/$name" >/dev/null 2>&1; rc=$?
    fi
    if [ $rc -eq 0 ]; then
        log "action=DELETE kind=$scope-branch status=ok item=$n branch=\"$name\" sha=$sha pr=$pr restore=\"git branch $name $sha\""
        history_record "${BB_SESSION:-$RUN_ID}" "$scope-branch" 0 "$name $(echo "$sha" | cut -c1-7)"
        echo "  removed $scope  $name  ($(echo "$sha" | cut -c1-7))"
        N_DONE=$((N_DONE + 1))
    else
        log "action=DELETE kind=$scope-branch status=failed item=$n rc=$rc branch=\"$name\" sha=$sha"
        echo "  ❌ failed (rc=$rc): $scope $name"
        N_FAILED=$((N_FAILED + 1))
    fi
}

execute_selected() {
    local n scope name sha reason pr age
    while IFS=$'\t' read -r n scope name sha reason pr age; do
        if ! is_selected "$n"; then
            log "action=DELETE kind=$scope-branch status=declined item=$n branch=\"$name\" sha=$sha pr=$pr"
            continue
        fi
        execute_item "$n" "$scope" "$name" "$sha" "$reason" "$pr" "$age"
    done < "$PLAN_FILE"
}

# --- Run ------------------------------------------------------------------------

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🌿 BuildBroom Branch Cleanup ($MODE)"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "Log: $LOG_FILE"

log "action=RUN status=started args=\"$ARGS\" remote=$REMOTE"

if [ "$FETCH" = true ]; then
    if git fetch --prune --quiet "$REMOTE" 2>/dev/null; then log "action=STEP name=fetch status=ok"
    else log "action=STEP name=fetch status=failed"; echo "⚠️  Could not fetch '$REMOTE'. Using what is already here."; fi
fi

load_pull_requests || { log "action=RUN status=finished items=0 failed=0 reason=no-pr-data"; exit 1; }

CURRENT="$(git symbolic-ref --short -q HEAD 2>/dev/null)"
WORKTREE_BRANCHES=$'\n'"$(git worktree list --porcelain 2>/dev/null | awk '/^branch / { sub("refs/heads/", "", $2); print $2 }')"$'\n'
DEFAULT_BRANCH="$(git symbolic-ref --short -q "refs/remotes/$REMOTE/HEAD" 2>/dev/null)"
DEFAULT_BRANCH="${DEFAULT_BRANCH#$REMOTE/}"
for BASE_REF in "refs/remotes/$REMOTE/${DEFAULT_BRANCH:-main}" "refs/remotes/$REMOTE/main" "refs/remotes/$REMOTE/master" "refs/heads/main" "refs/heads/master"; do
    git rev-parse --verify -q "$BASE_REF" >/dev/null 2>&1 && break
    BASE_REF=""
done
if [ -z "$BASE_REF" ]; then
    log "action=RUN status=failed reason=no-main-branch"
    echo "❌ Cannot find main or $REMOTE/main to compare with."; exit 1
fi
log "action=STEP name=base status=ok base=${BASE_REF#refs/} current=\"$CURRENT\""

[ "$DO_LOCAL" = true ] && plan_local
[ "$DO_REMOTE" = true ] && plan_remote

if [ "$N_PLAN" -eq 0 ]; then
    log "action=RUN status=finished items=0 failed=0 planned=0"
    echo ""; echo "✅ Nothing to clean up."; [ "$MODE" = "picked" ] && echo "The picked branches are gone or have changed."
    exit 0
fi

if [ "$MACHINE_LIST" = true ]; then
    awk -F'\t' -v OFS='\t' '{ print $2, $3, $4, $6, $7 }' "$PLAN_FILE" >&3
    log "action=RUN status=finished items=0 failed=0 planned=$N_PLAN"
    exit 0
fi

show_plan
echo "Found $N_PLAN branches."

case "$MODE" in
    dry-run)
        log "action=RUN status=finished items=0 failed=0 planned=$N_PLAN"
        echo "ℹ️  Nothing was deleted. Run buildbroom branches in a terminal to choose."
        echo "Log: $LOG_FILE"
        exit 0 ;;
    picked)
        # Only an exact match of scope, name and commit counts, so a branch that moved is left alone.
        SELECTED=","
        while IFS=$'\t' read -r n scope name sha rest; do
            case "$PICKS" in *$'\n'"$scope:$name:$sha"$'\n'*) SELECTED="$SELECTED$n," ;; esac
        done < "$PLAN_FILE"
        log "action=SELECTION status=picked selected=$(count_selected)" ;;
    interactive)
        echo ""
        choose_items
        if [ "$(count_selected)" -gt 0 ]; then
            echo ""
            confirm "Delete $(count_selected) selected branches? (remote ones are removed on $REMOTE)" || SELECTED=","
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

log "action=RUN status=finished items=$N_DONE failed=$N_FAILED planned=$N_PLAN"
echo ""
echo "✅ Removed $N_DONE branches. Failed: $N_FAILED."
echo "To bring one back: git branch <name> <sha>  (the sha is in the log)"
echo "Log: $LOG_FILE"
[ "$N_FAILED" -eq 0 ]
