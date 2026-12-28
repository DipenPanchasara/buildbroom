#!/bin/bash

# Scheduled Cleanup Script
# Runs the three cleanup scripts in one go, tells you when it starts and finishes
# (with numbers), and waits for a safe moment before it closes Xcode.
#
# Order: merged worktrees, merged branches, then Xcode leftovers (with --all).
#
# Usage:
#   buildbroom run --now          # show what would go, ask, then run
#   buildbroom run --now --yes    # run without asking (the menu bar app, after its own preview)
#   buildbroom run --dry-run      # list what would go; delete and close nothing
#   buildbroom run --scheduled    # what the scheduled launchd job runs
#   buildbroom run --retry        # what the 30 minute launchd job runs (does nothing unless a run is waiting)
#   buildbroom run --status       # show the state and the last log lines
#   buildbroom run --repo <path>  # a git repository to clean (repeat the flag for more)
#   buildbroom run --no-notify    # print only, no notifications
#   buildbroom items              # one line per thing that could be removed (for the app)
#   buildbroom remove <file>      # remove only the items whose ids are in the file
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
# BB_ name wins over the file (BB_IDLE_THRESHOLD in seconds, BB_WARN_SECONDS,
# BB_GIVE_UP_HOURS, BB_RETRY_MINUTES).
#
#   TASKS=worktrees,branches,xcode     which cleanups to run (add android, flutter, react-native)
#   ANDROID_STEPS=gradle,studio-caches   or all, emulators, system-images
#   ANDROID_DAYS=30  KEEP_EMULATORS=a,b   age limit, and emulators never removed
#   FLUTTER_STEPS=build   or all, pub-cache      FLUTTER_DAYS=30
#   PROJECT_DIRS=/a,/b    folders searched for Flutter and React Native projects (default: REPO)
#   RN_STEPS=build,metro-cache   or all, dependencies, package-caches      RN_DAYS=30
#   BRANCH_SCOPE=both                  local | remote | both
#   KEEP_BRANCHES=a,b  KEEP_WORKTREES=c   names to protect
#   XCODE_STEPS=all                    all | default | simulators,derived-data,device-support,spm-cache,compiler-caches,
#                                      documentation-cache,xcode-logs
#   XCODE_DAYS=30                      age limit for old DerivedData and unused simulators
#   CLOSE_XCODE=yes                    no: the Xcode step waits while Xcode is open
#   WARNING=fullscreen                 fullscreen | notification | none (before Xcode closes)
#   WARN_SECONDS=120  IDLE_MINUTES=10  RETRY_MINUTES=30  GIVE_UP_HOURS=24
#   KEEP_SIMULATORS=name1,name2        simulators the Xcode step never removes
#   NOTIFY=yes  REPO=/path/one,/path/two   git repositories for the worktree and branch steps
#
# Log: ~/Library/Logs/BuildBroom/scheduled-cleanup.log (one line per step).
# State: ~/Library/Logs/BuildBroom/scheduled-cleanup.state

set -uo pipefail

# ioreg lives in /usr/sbin, which a minimal PATH may not list.
PATH="$PATH:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin:$HOME/.local/bin:$HOME/.nix-profile/bin:/run/current-system/sw/bin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="${BB_SCRIPTS_DIR:-$SCRIPT_DIR}"
LOG_DIR="${BB_CLEANUP_LOG_DIR:-$HOME/Library/Logs/BuildBroom}"
LOG_FILE="$LOG_DIR/scheduled-cleanup.log"
STATE_FILE="$LOG_DIR/scheduled-cleanup.state"
LOCK_DIR="$LOG_DIR/scheduled-cleanup.lock"

POSTPONE_MINUTES=60
QUIT_WAIT="${BB_QUIT_WAIT:-30}"
CONFIG_FILE="${BB_CONFIG_FILE:-$SCRIPT_DIR/../cleanup.conf}"
PAUSE_FILE="$(dirname "$CONFIG_FILE")/paused"

# Each of these can be replaced for the script's own tests.
NOTIFY_CMD="${BB_NOTIFY_CMD:-}"
WARNING_CMD="${BB_WARNING_CMD:-}"
BUSY_CMD="${BB_BUSY_CMD:-}"
IDLE_CMD="${BB_IDLE_CMD:-}"
XCODE_OPEN_CMD="${BB_XCODE_OPEN_CMD:-}"
XCODE_QUIT_CMD="${BB_XCODE_QUIT_CMD:-}"
FREE_KB_CMD="${BB_FREE_KB_CMD:-}"

REPO=""
ACTION=""
NOTIFY=true
DRY_RUN=false
ASSUME_YES=false
FORCE_ASK=false
ONLY_FILE=""
RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
BB_SESSION="$RUN_ID"

usage() { awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "${BASH_SOURCE[0]}"; }

ARGS=("$@")
while [[ $# -gt 0 ]]; do
    case $1 in
        --yes|-y) ASSUME_YES=true; shift ;;
        --ask) FORCE_ASK=true; shift ;;
        --now) ACTION="now"; shift ;;
        --scheduled) ACTION="scheduled"; shift ;;
        --retry) ACTION="retry"; shift ;;
        --status) ACTION="status"; shift ;;
        --items) ACTION="items"; shift ;;
        --only) ACTION="chosen"; ONLY_FILE="${2:-}"; shift 2 ;;
        --dry-run) DRY_RUN=true; ACTION="${ACTION:-now}"; shift ;;
        --repo) REPO="${REPO:+$REPO,}${2:-}"; shift 2 ;;
        --no-notify) NOTIFY=false; shift ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

if [ -z "$ACTION" ]; then usage; exit 1; fi
# These two decide what the cleanup scripts below do, so nothing inherited may set them.
unset BB_LIST_ITEMS BB_ONLY_FILE
if [ "$ACTION" = "chosen" ]; then
    [ -f "$ONLY_FILE" ] || { echo "❌ No list of chosen items: $ONLY_FILE"; exit 1; }
    [ "$ASSUME_YES" = true ] || { echo "❌ Removing chosen items needs --yes."; exit 1; }
    # The scripts run from other folders, so the path must be a full one.
    case "$ONLY_FILE" in /*) ;; *) ONLY_FILE="$PWD/$ONLY_FILE" ;; esac
    export BB_ONLY_FILE="$ONLY_FILE"
fi
[ "$ACTION" != "items" ] || export BB_LIST_ITEMS=1

# shellcheck source=libexec/history.sh
source "$SCRIPT_DIR/history.sh"

# --- Settings -------------------------------------------------------------------

# One KEY=value line each. The file is read as text, never run as a script.
cfg() {
    local v
    v="$(tr -d '\r' < "$CONFIG_FILE" 2>/dev/null | sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" | tail -n 1 | sed 's/[[:space:]]*$//')"
    v="${v%\"}"; v="${v#\"}"
    echo "${v:-$2}"
}
lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }
number_or() { case "$1" in ''|*[!0-9]*) echo "$2" ;; *) echo "$1" ;; esac; }

IDLE_THRESHOLD="${BB_IDLE_THRESHOLD:-$(( $(number_or "$(cfg IDLE_MINUTES 10)" 10) * 60 ))}"
WARN_SECONDS="${BB_WARN_SECONDS:-$(number_or "$(cfg WARN_SECONDS 120)" 120)}"
GIVE_UP_HOURS="${BB_GIVE_UP_HOURS:-$(number_or "$(cfg GIVE_UP_HOURS 24)" 24)}"
RETRY_MINUTES="${BB_RETRY_MINUTES:-$(number_or "$(cfg RETRY_MINUTES 30)" 30)}"
TASKS="$(lower "$(cfg TASKS worktrees,branches,xcode)" | tr -d ' ')"
BRANCH_SCOPE="$(lower "$(cfg BRANCH_SCOPE both)")"
KEEP_BRANCHES="$(cfg KEEP_BRANCHES "")"
KEEP_WORKTREES="$(cfg KEEP_WORKTREES "")"
XCODE_STEPS="$(lower "$(cfg XCODE_STEPS all)" | tr -d ' ')"
XCODE_DAYS="$(cfg XCODE_DAYS 30)"
KEEP_SIMULATORS="$(cfg KEEP_SIMULATORS "")"
ANDROID_STEPS="$(lower "$(cfg ANDROID_STEPS gradle,studio-caches)" | tr -d ' ')"
ANDROID_DAYS="$(cfg ANDROID_DAYS 30)"
KEEP_EMULATORS="$(cfg KEEP_EMULATORS "")"
FLUTTER_STEPS="$(lower "$(cfg FLUTTER_STEPS build)" | tr -d ' ')"
FLUTTER_DAYS="$(cfg FLUTTER_DAYS 30)"
PROJECT_DIRS="$(cfg PROJECT_DIRS "")"
RN_STEPS="$(lower "$(cfg RN_STEPS build,metro-cache)" | tr -d ' ')"
RN_DAYS="$(cfg RN_DAYS 30)"
CLOSE_XCODE="$(lower "$(cfg CLOSE_XCODE yes)")"
WARNING="$(lower "$(cfg WARNING fullscreen)")"
[ "$(lower "$(cfg NOTIFY yes)")" = "no" ] && NOTIFY=false
[ -n "$REPO" ] || REPO="$(cfg REPO "")"

has_task() { case ",$TASKS," in *",$1,"*) return 0 ;; esac; return 1; }
# A setting that cannot be understood never widens what is removed: that step is left out and reported.
INVALID=""
invalid() { INVALID="$INVALID $1."; TASKS="$(printf '%s' ",$TASKS," | sed "s/,$2,/,/; s/^,//; s/,$//")"; }
case "$BRANCH_SCOPE" in local|remote|both) ;; *) invalid "BRANCH_SCOPE=$BRANCH_SCOPE is not local, remote or both" branches ;; esac
case "$XCODE_STEPS" in
    all|default) ;;
    *) for step in ${XCODE_STEPS//,/ }; do
           case "$step" in simulators|derived-data|device-support|spm-cache|compiler-caches|documentation-cache|xcode-logs) ;;
           *) invalid "XCODE_STEPS has an unknown step" xcode; break ;; esac
       done ;;
esac
case "$XCODE_DAYS" in ''|*[!0-9]*) invalid "XCODE_DAYS is not a number" xcode; XCODE_DAYS=30 ;; esac
if [ "$ANDROID_STEPS" != all ]; then
    for step in ${ANDROID_STEPS//,/ }; do
        case "$step" in gradle|studio-caches|emulators|system-images) ;;
        *) invalid "ANDROID_STEPS has an unknown step" android; break ;; esac
    done
fi
if [ "$FLUTTER_STEPS" != all ]; then
    for step in ${FLUTTER_STEPS//,/ }; do
        case "$step" in build|pub-cache) ;; *) invalid "FLUTTER_STEPS has an unknown step" flutter; break ;; esac
    done
fi
case "$FLUTTER_DAYS" in ''|*[!0-9]*) invalid "FLUTTER_DAYS is not a number" flutter; FLUTTER_DAYS=30 ;; esac
if [ "$RN_STEPS" != all ]; then
    for step in ${RN_STEPS//,/ }; do
        case "$step" in build|dependencies|metro-cache|package-caches) ;; *) invalid "RN_STEPS has an unknown step" react-native; break ;; esac
    done
fi
case "$RN_DAYS" in ''|*[!0-9]*) invalid "RN_DAYS is not a number" react-native; RN_DAYS=30 ;; esac
case "$ANDROID_DAYS" in ''|*[!0-9]*) invalid "ANDROID_DAYS is not a number" android; ANDROID_DAYS=30 ;; esac
[ "$CLOSE_XCODE" = "yes" ] || CLOSE_XCODE=no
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

# Paused from the menu bar or with "buildbroom pause": the schedule does nothing until resumed.
# Running by hand (--now, --dry-run) still works.
if [ -f "$PAUSE_FILE" ] && { [ "$ACTION" = "scheduled" ] || [ "$ACTION" = "retry" ]; }; then
    log "skipped reason=paused"; exit 0
fi

# Running by hand: show what would be removed and ask first.
if [ "$ACTION" = "now" ] && [ "$DRY_RUN" != true ] && [ "$ASSUME_YES" != true ]; then
    if [ ! -t 0 ] && [ "$FORCE_ASK" != true ]; then
        echo "❌ Running by hand needs a terminal to ask first. Add --yes to skip the question."; exit 1
    fi
    bash "${BASH_SOURCE[0]}" ${ARGS[@]+"${ARGS[@]}"} --dry-run
    printf '\nRemove what is listed above? Branches are not deleted. [y/N] > '
    answer=""; read -r answer || answer=""
    case "$answer" in y|Y|yes|YES) ;; *) echo "Nothing was removed."; log "declined"; exit 0 ;; esac
fi

# --- Helpers --------------------------------------------------------------------

now() { date +%s; }

notify() {
    local title="$1" message="$2"
    echo "🔔 $title: $message"
    log "notify title=\"$title\" message=\"$message\""
    [ "$NOTIFY" = true ] || return 0
    if [ -n "$NOTIFY_CMD" ]; then $NOTIFY_CMD "$title" "$message" >/dev/null 2>&1; return 0; fi
    bash "$SCRIPT_DIR/notify.sh" "$title" "$message" >/dev/null 2>&1 || true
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
    local app
    if [ -n "$XCODE_QUIT_CMD" ]; then $XCODE_QUIT_CMD
    else
        # Ask every open copy by its path: Xcode-beta.app or Xcode_26.app is not called "Xcode".
        /bin/ps -axo comm= | sed -n 's|^\(/.*\.app\)/Contents/MacOS/Xcode$|\1|p' | sort -u | while IFS= read -r app; do
            osascript -e 'on run argv' -e 'tell application (item 1 of argv) to quit' -e 'end run' "$app" >/dev/null 2>&1 </dev/null
        done
    fi
    for _ in $(seq 1 "$QUIT_WAIT"); do xcode_open || return 0; sleep 1; done
    return 1
}

# "Removed N <word>" from a script's last lines, or 0.
count_of() { printf '%s\n' "$1" | sed -n "s/.*Removed \([0-9][0-9]*\) $2.*/\1/p" | tail -n 1 | grep . || echo 0; }

run_script() {
    local name="$1"; shift
    local out
    local rc
    out="$(cd "${RUN_DIR:-$HOME}" && bash "$SCRIPTS/$name" "$@" 2>&1)"; rc=$?
    log "script name=$name args=\"$*\" exit=$rc"
    printf '%s\n' "$out"
    return $rc
}

# Kept in the state file, so a run that waits for Xcode still reports it at the end.
FAILED_STEPS=""
problem() {
    local seen; seen="$(state_get problems)"
    echo "⚠️  $1"; log "problem=\"$1\""
    [ "$DRY_RUN" = true ] && return 0
    # A chosen removal is not a scheduled run: its problems do not go into the run state.
    if [ "$ACTION" = "chosen" ]; then FAILED_STEPS=yes; history_record "$BB_SESSION" problem 0 "$1"; return 0; fi
    state_set problems "${seen:+$seen; }$1"
    history_record "$BB_SESSION" problem 0 "$1"
}

# --- Steps ----------------------------------------------------------------------

# A waiting notice is shown once per run, not at every retry.
notify_waiting() {
    state_set postponed_until "$(( $(now) + $2 * 60 ))"
    [ "$(state_get wait_notified)" = "1" ] && { log "waiting reason=\"$1\""; return 0; }
    state_set wait_notified 1
    notify "BuildBroom waiting" "Xcode step waits: $1. Trying again later."
}

# Arguments for the three scripts, built from the settings.
keep_args() { local names=() name; IFS=',' read -r -a names <<< "$1"; for name in ${names[@]+"${names[@]}"}; do name="${name#"${name%%[![:space:]]*}"}"; name="${name%"${name##*[![:space:]]}"}"; [ -n "$name" ] && printf '%s\n' --keep "$name"; done; return 0; }

# Android needs nothing closed: it skips whatever is in use.
android_phase() {
    local out rc args=(--days "$ANDROID_DAYS" --steps "$ANDROID_STEPS") line folder
    has_task android || return 0
    while IFS= read -r line; do [ -n "$line" ] && args+=("$line"); done < <(keep_args "$KEEP_EMULATORS")
    folder="$(cfg GRADLE_HOME_DIR "")"; [ -n "$folder" ] && args+=(--gradle-home "$folder")
    folder="$(cfg ANDROID_SDK_DIR "")"; [ -n "$folder" ] && args+=(--sdk "$folder")
    folder="$(cfg AVD_DIR "")"; [ -n "$folder" ] && args+=(--avd-home "$folder")
    if [ "$DRY_RUN" = true ]; then
        run_script android.sh "${args[@]}" --dry-run || problem "The Android list could not be made"; return 0
    fi
    out="$(run_script android.sh "${args[@]}" --apply --yes)"; rc=$?; echo "$out"
    [ $rc -eq 0 ] || problem "Android cleanup failed"
    [ "$ACTION" = "chosen" ] || state_set android "$(count_of "$out" items)"
}

flutter_phase() {
    local out rc args=(--days "$FLUTTER_DAYS" --steps "$FLUTTER_STEPS")
    has_task flutter || return 0
    # Without folders of their own, the git repositories are searched.
    [ -n "${PROJECT_DIRS:-$REPO}" ] && args+=(--projects "${PROJECT_DIRS:-$REPO}")
    if [ "$DRY_RUN" = true ]; then
        run_script flutter.sh "${args[@]}" --dry-run || problem "The Flutter list could not be made"; return 0
    fi
    out="$(run_script flutter.sh "${args[@]}" --apply --yes)"; rc=$?; echo "$out"
    [ $rc -eq 0 ] || problem "Flutter cleanup failed"
    [ "$ACTION" = "chosen" ] || state_set flutter "$(count_of "$out" items)"
}

react_native_phase() {
    local out rc args=(--days "$RN_DAYS" --steps "$RN_STEPS")
    has_task react-native || return 0
    [ -n "${PROJECT_DIRS:-$REPO}" ] && args+=(--projects "${PROJECT_DIRS:-$REPO}")
    if [ "$DRY_RUN" = true ]; then
        run_script react-native.sh "${args[@]}" --dry-run || problem "The React Native list could not be made"; return 0
    fi
    out="$(run_script react-native.sh "${args[@]}" --apply --yes)"; rc=$?; echo "$out"
    [ $rc -eq 0 ] || problem "React Native cleanup failed"
    [ "$ACTION" = "chosen" ] || state_set react_native "$(count_of "$out" items)"
}

git_phase() {
    local out rc mode=(--apply --yes) args=() line repos=() repo worktrees=0 waiting=0 n
    [ "$DRY_RUN" = true ] && mode=(--dry-run)
    IFS=',' read -r -a repos <<< "$REPO"
    if [ -z "$REPO" ] && { has_task worktrees || has_task branches; }; then
        echo "ℹ️  No git repository is set: the worktree and branch steps are skipped."
        log "skipped steps=worktrees,branches reason=no-repository"
    fi
    for repo in ${repos[@]+"${repos[@]}"}; do
        [ -n "$repo" ] || continue
        if [ ! -d "$repo" ]; then problem "Repository not found: $repo"; continue; fi
        export RUN_DIR="$repo"
        if has_task worktrees; then
            args=("${mode[@]}")
            while IFS= read -r line; do [ -n "$line" ] && args+=("$line"); done < <(keep_args "$KEEP_WORKTREES")
            out="$(run_script worktrees.sh "${args[@]}")"; rc=$?
            [ "$DRY_RUN" = true ] && echo "$out" || echo "$out" | tail -n 4
            [ $rc -eq 0 ] || problem "Worktree cleanup failed in ${repo##*/}"
            n="$(count_of "$out" worktrees)"; worktrees=$((worktrees + n))
        fi
        if has_task branches; then
            # Branches are never deleted by a run: they are listed, and you pick.
            args=(--dry-run)
            [ "$BRANCH_SCOPE" = "local" ] && args+=(--local)
            [ "$BRANCH_SCOPE" = "remote" ] && args+=(--remote)
            while IFS= read -r line; do [ -n "$line" ] && args+=("$line"); done < <(keep_args "$KEEP_BRANCHES")
            out="$(run_script branches.sh "${args[@]}")"; rc=$?; echo "$out"
            n="$(printf '%s\n' "$out" | sed -n 's/^Found \([0-9][0-9]*\) branches.*/\1/p' | tail -n 1)"
            waiting=$((waiting + ${n:-0}))
            case "$rc:$out" in
                *"Cannot read the remote"*|[1-9]*) problem "Branches could not be checked in ${repo##*/}" ;;
            esac
            [ "${n:-0}" -gt 0 ] && echo "To choose: cd \"$repo\" && buildbroom branches"
        fi
    done
    unset RUN_DIR
    has_task worktrees && state_set worktrees "$worktrees"
    has_task branches && state_set branches_waiting "$waiting"
    android_phase
    flutter_phase
    react_native_phase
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
    local reason code out rc flags=() line
    has_task xcode || return 0
    while IFS= read -r line; do flags+=("$line"); done < <(xcode_flags)
    if [ "$DRY_RUN" = true ]; then
        run_script xcode.sh "${flags[@]}" --dry-run || problem "The Xcode list could not be made"; return 0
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
                notify "BuildBroom postponed" "Xcode step moved by $POSTPONE_MINUTES minutes."; return 1 ;;
            11) notify "BuildBroom skipped" "Xcode step skipped until the next run."; return 2 ;;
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
    out="$(run_script xcode.sh "${flags[@]}" --apply --yes)"; rc=$?; echo "$out" | tail -n 4
    [ $rc -eq 0 ] || problem "Xcode cleanup failed"
    state_set xcode "$(count_of "$out" items)"
    return 0
}

finish() {
    local before="$1" after freed
    after="$(free_kb)"; freed=$(( after - before )); [ "$freed" -lt 0 ] && freed=0
    local parts=""
    has_task worktrees && parts="$parts, $(state_get worktrees) worktrees"
    has_task xcode && parts="$parts, $(state_get xcode) Xcode items"
    has_task android && parts="$parts, $(state_get android) Android items"
    has_task flutter && parts="$parts, $(state_get flutter) Flutter items"
    has_task react-native && parts="$parts, $(state_get react_native) React Native items"
    local removed="Removed ${parts#, }." extra="" waiting problems title="BuildBroom finished"
    [ -n "$parts" ] || removed=""
    waiting="$(state_get branches_waiting)"; problems="$(state_get problems)"
    has_task branches && [ "${waiting:-0}" -gt 0 ] && extra=" $waiting branches wait for your choice."
    [ -n "$problems" ] && { title="BuildBroom finished with problems"; extra="$extra $problems. See the log."; }
    notify "$title" "$removed Freed $(gb "$freed") GB, $(gb "$after") GB free.$extra"
    state_set last_result "$removed Freed $(gb "$freed") GB.$extra"
    state_set last_run "$(now)"
    bash "$SCRIPT_DIR/history.sh" --session "$BB_SESSION"
    [ -n "$problems" ] || state_set last_success "$(now)"
    state_clear pending_since; state_clear postponed_until; state_clear git_done; state_clear wait_notified
    log "finished freed_kb=$freed free_kb=$after"
}

# Listing for the choose screen, or removing what was chosen there. Every step of each chosen
# cleanup is looked at, with the same age limits and keep lists as a run. Branches have their
# own screen. Xcode is never closed: its scripts skip what it is using.
chosen_phase() {
    local mode=(--apply --yes) args line repos=() repo
    XCODE_STEPS=all; ANDROID_STEPS=all; FLUTTER_STEPS=all; RN_STEPS=all
    if [ "$ACTION" = "items" ]; then mode=(--dry-run); DRY_RUN=true; fi
    IFS=',' read -r -a repos <<< "$REPO"
    for repo in ${repos[@]+"${repos[@]}"}; do
        has_task worktrees && [ -n "$repo" ] || continue
        if [ ! -d "$repo" ]; then problem "Repository not found: $repo"; continue; fi
        export RUN_DIR="$repo"
        args=("${mode[@]}")
        while IFS= read -r line; do [ -n "$line" ] && args+=("$line"); done < <(keep_args "$KEEP_WORKTREES")
        run_script worktrees.sh "${args[@]}" || problem "Worktree cleanup failed in ${repo##*/}"
    done
    unset RUN_DIR
    android_phase
    flutter_phase
    react_native_phase
    has_task xcode || return 0
    args=()
    while IFS= read -r line; do args+=("$line"); done < <(xcode_flags)
    run_script xcode.sh "${args[@]}" "${mode[@]}" || problem "Xcode cleanup failed"
}

# --- Main -----------------------------------------------------------------------

if [ "$ACTION" = "items" ]; then
    chosen_phase
    [ -z "$INVALID" ] || echo "⚠️  Skipped because of a setting:$INVALID"
    exit 0
fi


# Only one run at a time. A lock left by a process that is gone is removed.
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    old="$(cat "$LOCK_DIR/pid" 2>/dev/null)"
    if [ -n "$old" ] && kill -0 "$old" 2>/dev/null; then
        log "skipped reason=already-running pid=$old"
        [ "$ACTION" != "chosen" ] || { echo "❌ A cleanup is already running. Try again when it is done."; exit 1; }
        exit 0
    fi
    rm -rf "$LOCK_DIR"; mkdir "$LOCK_DIR" || exit 1
fi
echo $$ > "$LOCK_DIR/pid"
trap 'rm -rf "$LOCK_DIR"' EXIT

if [ "$ACTION" = "chosen" ]; then
    export BB_SESSION="$RUN_ID"; history_record "$BB_SESSION" run 0 chosen
    log "started chosen=$(awk 'END { print NR }' "$BB_ONLY_FILE")"
    chosen_phase
    [ -z "$INVALID" ] || echo "⚠️  Skipped because of a setting:$INVALID"
    bash "$SCRIPT_DIR/history.sh" --session "$BB_SESSION"
    [ -z "$FAILED_STEPS" ]
    exit
fi

started="$(now)"
case "$ACTION" in
    scheduled|now)
        if [ "$DRY_RUN" != true ]; then
            export BB_SESSION="$RUN_ID"; state_set session "$BB_SESSION"; history_record "$BB_SESSION" run 0 "$ACTION"
            state_set pending_since "$started"; state_clear postponed_until; state_clear git_done; state_clear wait_notified; state_clear xcode; state_clear android; state_clear flutter; state_clear react_native; state_clear problems; state_clear branches_waiting
            [ -z "$INVALID" ] || problem "Skipped because of a setting:$INVALID"
            state_set free_before_kb "$(free_kb)"
            notify "BuildBroom started" "$(gb "$(free_kb)") GB free. Running: ${TASKS//,/, }."
        fi ;;
    retry)
        pending="$(state_get pending_since)"
        [ -n "$pending" ] || exit 0
        BB_SESSION="$(state_get session)"; export BB_SESSION="${BB_SESSION:-$RUN_ID}"
        if [ "$(now)" -ge $(( pending + GIVE_UP_HOURS * 3600 )) ]; then
            notify "BuildBroom skipped" "Xcode step skipped this run: it kept waiting for $GIVE_UP_HOURS hours."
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
if [ "$DRY_RUN" = true ]; then [ -z "$INVALID" ] || echo "⚠️  Skipped because of a setting:$INVALID"; exit 0; fi
case $result in
    0|2) finish "$before"; [ -z "$(state_get problems)" ] || exit 1 ;;
    *) log "waiting until=$(state_get postponed_until)" ;;
esac
exit 0
