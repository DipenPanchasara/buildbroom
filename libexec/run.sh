#!/bin/bash

# Scheduled Cleanup Script
# Runs the three cleanup scripts in one go, tells you when it starts and finishes
# (with numbers), and waits for a safe moment before it closes Xcode.
#
# Order: merged worktrees, merged branches, then Xcode leftovers (with --all).
#
# Usage:
#   maccleaner run --now          # run now, as if the scheduled time had come
#   maccleaner run --dry-run      # list what would go; delete and close nothing
#   maccleaner run --scheduled    # what the scheduled launchd job runs
#   maccleaner run --retry        # what the 30 minute launchd job runs (does nothing unless a run is waiting)
#   maccleaner run --status       # show the state and the last log lines
#   maccleaner run --repo <path>  # a git repository to clean (repeat the flag for more)
#   maccleaner run --no-notify    # print only, no notifications
#
# When is Xcode closed?
#   - A build or test is running, or you used the Mac in the last 10 minutes while
#     Xcode is open: the Xcode step waits and is tried again every 30 minutes.
#   - Otherwise a full-screen warning counts down 2 minutes (Start now, Postpone
#     1 hour, Skip this run). Then Xcode is asked to quit. It is never force-quit:
#     if it shows a "save changes" question, the step waits and tries again.
#   - After 24 hours of waiting the Xcode step is skipped for that run.
#   Worktrees and branches do not need Xcode closed, so they run first.
#
# Settings come from cleanup.conf one folder up (written by
# setup.sh; edit it by hand or run the installer with --configure).
# Without that file the defaults below apply. An environment variable of the same
# MC_ name wins over the file (MC_IDLE_THRESHOLD in seconds, MC_WARN_SECONDS,
# MC_GIVE_UP_HOURS, MC_RETRY_MINUTES).
#
#   TASKS=worktrees,branches,xcode     which cleanups to run
#   BRANCH_SCOPE=both                  local | remote | both
#   KEEP_BRANCHES=a,b  KEEP_WORKTREES=c   names to protect
#   XCODE_STEPS=all                    all | default | simulators,derived-data,device-support,spm-cache,compiler-caches
#   XCODE_DAYS=30                      age limit for old DerivedData and unused simulators
#   CLOSE_XCODE=yes                    no: the Xcode step waits while Xcode is open
#   WARNING=fullscreen                 fullscreen | notification | none (before Xcode closes)
#   WARN_SECONDS=120  IDLE_MINUTES=10  RETRY_MINUTES=30  GIVE_UP_HOURS=24
#   KEEP_SIMULATORS=name1,name2        simulators the Xcode step never removes
#   NOTIFY=yes  REPO=/path/one,/path/two   git repositories for the worktree and branch steps
#
# Log: ~/Library/Logs/MacCleaner/scheduled-cleanup.log (one line per step).
# State: ~/Library/Logs/MacCleaner/scheduled-cleanup.state

set -uo pipefail

# ioreg lives in /usr/sbin, which a minimal PATH may not list.
PATH="$PATH:/usr/sbin:/sbin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="${MC_SCRIPTS_DIR:-$SCRIPT_DIR}"
LOG_DIR="${MC_CLEANUP_LOG_DIR:-$HOME/Library/Logs/MacCleaner}"
LOG_FILE="$LOG_DIR/scheduled-cleanup.log"
STATE_FILE="$LOG_DIR/scheduled-cleanup.state"
LOCK_DIR="$LOG_DIR/scheduled-cleanup.lock"

POSTPONE_MINUTES=60
QUIT_WAIT="${MC_QUIT_WAIT:-30}"
CONFIG_FILE="${MC_CONFIG_FILE:-$SCRIPT_DIR/../cleanup.conf}"
PAUSE_FILE="$(dirname "$CONFIG_FILE")/paused"

# Each of these can be replaced for the script's own tests.
NOTIFY_CMD="${MC_NOTIFY_CMD:-}"
WARNING_CMD="${MC_WARNING_CMD:-}"
BUSY_CMD="${MC_BUSY_CMD:-}"
IDLE_CMD="${MC_IDLE_CMD:-}"
XCODE_OPEN_CMD="${MC_XCODE_OPEN_CMD:-}"
XCODE_QUIT_CMD="${MC_XCODE_QUIT_CMD:-}"
FREE_KB_CMD="${MC_FREE_KB_CMD:-}"

REPO=""
ACTION=""
NOTIFY=true
DRY_RUN=false
RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"

usage() { awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "${BASH_SOURCE[0]}"; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --now) ACTION="now"; shift ;;
        --scheduled) ACTION="scheduled"; shift ;;
        --retry) ACTION="retry"; shift ;;
        --status) ACTION="status"; shift ;;
        --dry-run) DRY_RUN=true; ACTION="${ACTION:-now}"; shift ;;
        --repo) REPO="${REPO:+$REPO,}${2:-}"; shift 2 ;;
        --no-notify) NOTIFY=false; shift ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

if [ -z "$ACTION" ]; then usage; exit 1; fi

# --- Settings -------------------------------------------------------------------

# One KEY=value line each. The file is read as text, never run as a script.
cfg() {
    local v
    v="$(sed -n "s/^$1=//p" "$CONFIG_FILE" 2>/dev/null | tail -n 1)"
    v="${v%\"}"; v="${v#\"}"
    echo "${v:-$2}"
}
number_or() { case "$1" in ''|*[!0-9]*) echo "$2" ;; *) echo "$1" ;; esac; }

IDLE_THRESHOLD="${MC_IDLE_THRESHOLD:-$(( $(number_or "$(cfg IDLE_MINUTES 10)" 10) * 60 ))}"
WARN_SECONDS="${MC_WARN_SECONDS:-$(number_or "$(cfg WARN_SECONDS 120)" 120)}"
GIVE_UP_HOURS="${MC_GIVE_UP_HOURS:-$(number_or "$(cfg GIVE_UP_HOURS 24)" 24)}"
RETRY_MINUTES="${MC_RETRY_MINUTES:-$(number_or "$(cfg RETRY_MINUTES 30)" 30)}"
TASKS="$(cfg TASKS worktrees,branches,xcode)"
BRANCH_SCOPE="$(cfg BRANCH_SCOPE both)"
KEEP_BRANCHES="$(cfg KEEP_BRANCHES "")"
KEEP_WORKTREES="$(cfg KEEP_WORKTREES "")"
XCODE_STEPS="$(cfg XCODE_STEPS all)"
XCODE_DAYS="$(number_or "$(cfg XCODE_DAYS 30)" 30)"
KEEP_SIMULATORS="$(cfg KEEP_SIMULATORS "")"
CLOSE_XCODE="$(cfg CLOSE_XCODE yes)"
WARNING="$(cfg WARNING fullscreen)"
[ "$(cfg NOTIFY yes)" = "no" ] && NOTIFY=false
[ -n "$REPO" ] || REPO="$(cfg REPO "")"

has_task() { case ",$TASKS," in *",$1,"*) return 0 ;; esac; return 1; }
# Only known step names reach the Xcode script.
case "$XCODE_STEPS" in *[!a-z,-]*) XCODE_STEPS="all" ;; esac
case "$BRANCH_SCOPE" in local|remote|both) ;; *) BRANCH_SCOPE="both" ;; esac
case "$WARNING" in fullscreen|notification|none) ;; *) WARNING="fullscreen" ;; esac
mkdir -p "$LOG_DIR" && touch "$LOG_FILE" || { echo "❌ Cannot write the log: $LOG_FILE"; exit 1; }

log() { printf '%s run=%s action=%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$RUN_ID" "$ACTION" "$*" >> "$LOG_FILE"; }

# --- State: key=value lines -----------------------------------------------------

state_get() { sed -n "s/^$1=//p" "$STATE_FILE" 2>/dev/null | tail -n 1; }
state_set() {
    local tmp; tmp="$(mktemp)"
    { grep -v "^$1=" "$STATE_FILE" 2>/dev/null; echo "$1=$2"; } > "$tmp" && mv "$tmp" "$STATE_FILE"
}
state_clear() { local tmp; tmp="$(mktemp)"; { grep -v "^$1=" "$STATE_FILE" 2>/dev/null; true; } > "$tmp" && mv "$tmp" "$STATE_FILE"; }

if [ "$ACTION" = "status" ]; then
    echo "State: $STATE_FILE"; cat "$STATE_FILE" 2>/dev/null || echo "(no state yet)"
    echo; echo "Log: $LOG_FILE"; tail -n 15 "$LOG_FILE"
    exit 0
fi

# Paused from the menu bar or with "maccleaner pause": the schedule does nothing until resumed.
# Running by hand (--now, --dry-run) still works.
if [ -f "$PAUSE_FILE" ] && { [ "$ACTION" = "scheduled" ] || [ "$ACTION" = "retry" ]; }; then
    log "skipped reason=paused"; exit 0
fi

# --- Helpers --------------------------------------------------------------------

now() { date +%s; }

notify() {
    local title="$1" message="$2"
    echo "🔔 $title: $message"
    log "notify title=\"$title\" message=\"$message\""
    [ "$NOTIFY" = true ] || return 0
    if [ -n "$NOTIFY_CMD" ]; then $NOTIFY_CMD "$title" "$message" >/dev/null 2>&1; return 0; fi
    local t="${title//\"/\\\"}" m="${message//\"/\\\"}"
    osascript -e "display notification \"$m\" with title \"$t\"" >/dev/null 2>&1 || true
}

free_kb() {
    if [ -n "$FREE_KB_CMD" ]; then $FREE_KB_CMD; return; fi
    df -k / | awk 'NR == 2 { print $4 }'
}
gb() { awk -v kb="$1" 'BEGIN { printf "%.1f", kb / 1048576 }'; }

xcode_open() {
    if [ -n "$XCODE_OPEN_CMD" ]; then $XCODE_OPEN_CMD; return; fi
    pgrep -x Xcode >/dev/null 2>&1
}

idle_seconds() {
    if [ -n "$IDLE_CMD" ]; then $IDLE_CMD; return; fi
    ioreg -c IOHIDSystem 2>/dev/null | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'
}

# Prints why the Xcode step must wait, or nothing when it is safe to go on.
busy_reason() {
    local reason idle
    if [ -n "$BUSY_CMD" ]; then reason="$($BUSY_CMD)"
    else reason="$(pgrep -x 'xcodebuild|swift-build|swift-test|xctest|swift-frontend' 2>/dev/null | head -n 1)"
         [ -n "$reason" ] && reason="a build or test is running"; fi
    if [ -n "$reason" ]; then echo "$reason"; return; fi
    if xcode_open && [ "$CLOSE_XCODE" = "no" ]; then echo "Xcode is open and closing it is turned off"; return; fi
    if xcode_open; then
        idle="$(idle_seconds)"; idle="${idle:-0}"
        [ "$idle" -lt "$IDLE_THRESHOLD" ] && echo "Xcode is open and the Mac was used $idle seconds ago"
    fi
}

# Shows the full-screen warning. Exit 0 go on, 10 postpone, 11 skip. Anything else: use a notification.
show_warning() {
    local message="Xcode will close in $((WARN_SECONDS / 60)) minutes for the scheduled cleanup. Save your work now."
    if [ -n "$WARNING_CMD" ]; then $WARNING_CMD "$WARN_SECONDS" "$message"; return $?; fi
    osascript -l JavaScript "$SCRIPTS/warning.js" "$WARN_SECONDS" "$message"
}

quit_xcode() {
    local i
    if [ -n "$XCODE_QUIT_CMD" ]; then $XCODE_QUIT_CMD; else osascript -e 'tell application "Xcode" to quit' >/dev/null 2>&1; fi
    for i in $(seq 1 "$QUIT_WAIT"); do xcode_open || return 0; sleep 1; done
    return 1
}

# "Removed N <word>" from a script's last lines, or 0.
count_of() { printf '%s\n' "$1" | sed -n "s/.*Removed \([0-9][0-9]*\) $2.*/\1/p" | tail -n 1 | grep . || echo 0; }

run_script() {
    local name="$1"; shift
    local out
    out="$(cd "${RUN_DIR:-$HOME}" && bash "$SCRIPTS/$name" "$@" 2>&1)"
    log "script name=$name args=\"$*\" exit=$?"
    printf '%s\n' "$out"
}

# --- Steps ----------------------------------------------------------------------

# A waiting notice is shown once per run, not at every retry.
notify_waiting() {
    state_set postponed_until "$(( $(now) + $2 * 60 ))"
    [ "$(state_get wait_notified)" = "1" ] && { log "waiting reason=\"$1\""; return 0; }
    state_set wait_notified 1
    notify "MacCleaner waiting" "Xcode step waits: $1. Trying again later."
}

# Arguments for the three scripts, built from the settings.
keep_args() { local names=() name; IFS=',' read -r -a names <<< "$1"; for name in ${names[@]+"${names[@]}"}; do [ -n "$name" ] && printf '%s\n' --keep "$name"; done; return 0; }

git_phase() {
    local out mode=(--apply --yes) args=() line repos=() repo worktrees=0 branches=0 n
    [ "$DRY_RUN" = true ] && mode=(--dry-run)
    IFS=',' read -r -a repos <<< "$REPO"
    if [ -z "$REPO" ] && { has_task worktrees || has_task branches; }; then
        echo "ℹ️  No git repository is set: the worktree and branch steps are skipped."
        log "skipped steps=worktrees,branches reason=no-repository"
    fi
    for repo in ${repos[@]+"${repos[@]}"}; do
        [ -n "$repo" ] || continue
        if [ ! -d "$repo" ]; then log "skipped repo=\"$repo\" reason=missing"; echo "⚠️  Repository not found: $repo"; continue; fi
        export RUN_DIR="$repo"
        if has_task worktrees; then
            args=("${mode[@]}")
            while IFS= read -r line; do [ -n "$line" ] && args+=("$line"); done < <(keep_args "$KEEP_WORKTREES")
            out="$(run_script worktrees.sh "${args[@]}")"; echo "$out" | tail -n 4
            n="$(count_of "$out" worktrees)"; worktrees=$((worktrees + n))
        fi
        if has_task branches; then
            args=("${mode[@]}")
            [ "$BRANCH_SCOPE" = "local" ] && args+=(--local)
            [ "$BRANCH_SCOPE" = "remote" ] && args+=(--remote)
            while IFS= read -r line; do [ -n "$line" ] && args+=("$line"); done < <(keep_args "$KEEP_BRANCHES")
            out="$(run_script branches.sh "${args[@]}")"; echo "$out" | tail -n 4
            n="$(count_of "$out" branches)"; branches=$((branches + n))
        fi
    done
    unset RUN_DIR
    has_task worktrees && state_set worktrees "$worktrees"
    has_task branches && state_set branches "$branches"
    state_set git_done 1
}

# The step flags for xcode.sh, one per line.
xcode_flags() {
    local step
    case "$XCODE_STEPS" in
        all) echo "--all" ;;
        default|"") ;;
        *) for step in ${XCODE_STEPS//,/ }; do echo "--$step"; done ;;
    esac
    echo "--days"; echo "$XCODE_DAYS"
    keep_args "$KEEP_SIMULATORS"
}

# Returns 0 when Xcode cleanup ran, 1 when it must wait, 2 when it was skipped for this run.
xcode_phase() {
    local reason code out flags=() line
    has_task xcode || return 0
    while IFS= read -r line; do flags+=("$line"); done < <(xcode_flags)
    if [ "$DRY_RUN" = true ]; then
        run_script xcode.sh "${flags[@]}" --dry-run | tail -n 6; return 0
    fi
    reason="$(busy_reason)"
    if [ -n "$reason" ]; then
        notify_waiting "$reason" "$RETRY_MINUTES"
        return 1
    fi
    if xcode_open; then
        case "$WARNING" in
            fullscreen) show_warning; code=$? ;;
            notification) code=99 ;;
            none) code=0 ;;
        esac
        case $code in
            0) ;;
            10) state_set postponed_until "$(( $(now) + POSTPONE_MINUTES * 60 ))"
                notify "MacCleaner postponed" "Xcode step moved by $POSTPONE_MINUTES minutes."; return 1 ;;
            11) notify "MacCleaner skipped" "Xcode step skipped until the next run."; return 2 ;;
            *) notify "Xcode closes soon" "Xcode will close in $((WARN_SECONDS / 60)) minutes for the scheduled cleanup. Save your work."
               sleep "$WARN_SECONDS"
               reason="$(busy_reason)"
               if [ -n "$reason" ]; then
                   notify_waiting "$reason" "$RETRY_MINUTES"; return 1
               fi ;;
        esac
        if ! quit_xcode; then
            notify_waiting "Xcode did not close (it may ask to save)" "$RETRY_MINUTES"
            return 1
        fi
        log "xcode closed"
    fi
    out="$(run_script xcode.sh "${flags[@]}" --apply --yes)"; echo "$out" | tail -n 4
    state_set xcode "$(count_of "$out" items)"
    return 0
}

finish() {
    local before="$1" after freed
    after="$(free_kb)"; freed=$(( after - before )); [ "$freed" -lt 0 ] && freed=0
    local parts=""
    has_task worktrees && parts="$parts, $(state_get worktrees) worktrees"
    has_task branches && parts="$parts, $(state_get branches) branches"
    has_task xcode && parts="$parts, $(state_get xcode) Xcode items"
    notify "MacCleaner finished" "Removed ${parts#, }. Freed $(gb "$freed") GB, $(gb "$after") GB free."
    state_set last_result "Removed ${parts#, }. Freed $(gb "$freed") GB."
    state_set last_success "$(now)"
    state_clear pending_since; state_clear postponed_until; state_clear git_done; state_clear wait_notified
    log "finished freed_kb=$freed free_kb=$after"
}

# --- Main -----------------------------------------------------------------------


# Only one run at a time. A lock left by a process that is gone is removed.
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    old="$(cat "$LOCK_DIR/pid" 2>/dev/null)"
    if [ -n "$old" ] && kill -0 "$old" 2>/dev/null; then log "skipped reason=already-running pid=$old"; exit 0; fi
    rm -rf "$LOCK_DIR"; mkdir "$LOCK_DIR" || exit 1
fi
echo $$ > "$LOCK_DIR/pid"
trap 'rm -rf "$LOCK_DIR"' EXIT

started="$(now)"
case "$ACTION" in
    scheduled|now)
        if [ "$DRY_RUN" != true ]; then
            state_set pending_since "$started"; state_clear postponed_until; state_clear git_done; state_clear wait_notified; state_clear xcode
            state_set free_before_kb "$(free_kb)"
            notify "MacCleaner started" "$(gb "$(free_kb)") GB free. Running: ${TASKS//,/, }."
        fi ;;
    retry)
        pending="$(state_get pending_since)"
        [ -n "$pending" ] || exit 0
        if [ "$(now)" -ge $(( pending + GIVE_UP_HOURS * 3600 )) ]; then
            notify "MacCleaner skipped" "Xcode step skipped this run: it kept waiting for $GIVE_UP_HOURS hours."
            state_clear pending_since; state_clear postponed_until; state_clear git_done
            exit 0
        fi
        until="$(state_get postponed_until)"
        [ -n "$until" ] && [ "$(now)" -lt "$until" ] && exit 0 ;;
esac

before="$(state_get free_before_kb)"; before="${before:-$(free_kb)}"
log "started repos=\"$REPO\" dry_run=$DRY_RUN"
[ "$(state_get git_done)" = "1" ] && [ "$DRY_RUN" != true ] || git_phase
xcode_phase; result=$?
if [ "$DRY_RUN" = true ]; then exit 0; fi
case $result in
    0|2) finish "$before" ;;
    *) log "waiting until=$(state_get postponed_until)" ;;
esac
exit 0
