#!/bin/bash

# Install BuildBroom
# Sets up the scheduled cleanup on this Mac. It checks what is installed, asks only
# what applies to your setup, offers to fix what is missing, tests the notification and
# the full-screen warning, and then writes the schedule.
#
# What it sets up:
#   - two launchd agents: com.buildbroom.cleanup (starts a run on your schedule)
#     and com.buildbroom.cleanup-retry (every 30 minutes; does nothing unless a
#     run is waiting for a safe moment)
#   - a copy of the scripts and your settings in ~/Library/Application Support/BuildBroom,
#     so the schedule keeps working when you switch branches or remove a worktree
#
# Usage:
#   buildbroom setup                  # in a terminal: check, ask, test, install
#   buildbroom setup --check          # only report what is ready and what is missing
#   buildbroom setup --configure      # change the settings of an installed schedule
#   buildbroom setup --yes            # no questions: use the detected defaults and your flags
#   buildbroom setup --dry-run        # show what would be written, change nothing
#   buildbroom setup --status         # installed? settings? last run?
#   buildbroom setup --uninstall      # stop the schedule and remove the copy
#
# Settings (each also asked in the terminal; flags skip the question):
#   --frequency daily|weekly|monthly        default weekly
#   --days 0,3                              weekly: weekdays (0 = Sunday); monthly: day of month (1-28)
#   --time 10:00                            24 hour clock, Mac local time
#   --tasks worktrees,branches,xcode        default: everything this Mac can do
#   --branch-scope local|remote|both        default both
#   --xcode-steps all|default|<list>        list of simulators,derived-data,device-support,spm-cache,compiler-caches,
#                                           documentation-cache,xcode-logs
#   --xcode-days 30                         age limit for old DerivedData and unused simulators
#   --no-close-xcode                        never close Xcode; the Xcode step waits until it is closed
#   --warning fullscreen|notification|none  what you see before Xcode is closed
#   --warn-seconds 120   --idle-minutes 10  countdown length; how long you must be away from the Mac
#   --retry-minutes 30   --give-up-hours 24 how often a waiting run tries again, and when it gives up
#   --keep-branches a,b  --keep-worktrees c names that are never removed
#   --no-notify                             no notifications
#   --repo <path>                           a git repository for the worktree and branch steps (repeat for more;
#                                           default: the repository you run this in)
#   --keep-simulators a,b                   simulator names the Xcode step never removes
#   --ask                                   read answers from standard input even without a terminal
#
# The Mac must be awake. If it was asleep at the set time, launchd runs the job when it wakes.

set -uo pipefail

# ioreg and lsof live in /usr/sbin, which a minimal PATH may not list.
PATH="$PATH:/usr/sbin:/sbin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABEL="com.buildbroom.cleanup"
RETRY_LABEL="$LABEL-retry"
SUPPORT_DIR="${BB_SUPPORT_DIR:-$HOME/Library/Application Support/BuildBroom}"
AGENTS_DIR="${BB_LAUNCH_AGENTS_DIR:-$HOME/Library/LaunchAgents}"
LOG_DIR="${BB_CLEANUP_LOG_DIR:-$HOME/Library/Logs/BuildBroom}"
CONFIG_FILE="$SUPPORT_DIR/cleanup.conf"
FILES=(setup.sh run.sh worktrees.sh branches.sh xcode.sh android.sh flutter.sh react-native.sh common.sh history.sh notify.sh warning.js)      # copied from this folder to $SUPPORT_DIR/libexec
APP_PATH="${BB_APP_PATH:-$HOME/Applications/BuildBroom.app}"
MENU_LABEL="com.buildbroom.menubar"
MENU_PLIST="$AGENTS_DIR/$MENU_LABEL.plist"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
MIN_MACOS=12
CORE_TOOLS=(osascript launchctl plutil pgrep ioreg lsof awk sed df git)

ACTION="install"
DRY_RUN=false
ASSUME_YES=false
FORCE_ASK=false
INTERACTIVE=false
OPT_SET=","            # settings given as flags, so they are not asked

usage() { awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "${BASH_SOURCE[0]}"; }

# Settings and their defaults. A saved settings file replaces the defaults; flags replace both.
FREQUENCY=weekly; SCHEDULE_DAYS=0; TIME_OF_DAY=10:00; TASKS=""; BRANCH_SCOPE=both
XCODE_STEPS=all; XCODE_DAYS=30; CLOSE_XCODE=yes; WARNING=fullscreen; WARN_SECONDS=120
IDLE_MINUTES=10; RETRY_MINUTES=30; GIVE_UP_HOURS=24; KEEP_BRANCHES=""; KEEP_WORKTREES=""
NOTIFY=yes; REPO=""; KEEP_SIMULATORS=""
ANDROID_STEPS=gradle,studio-caches; ANDROID_DAYS=30; KEEP_EMULATORS=""
FLUTTER_STEPS=build; FLUTTER_DAYS=30; PROJECT_DIRS=""
RN_STEPS=build,metro-cache; RN_DAYS=30
# Folders that are not in their usual place. A scheduled job does not see your shell's variables.
GRADLE_HOME_DIR="${GRADLE_USER_HOME:-}"; ANDROID_SDK_DIR="${ANDROID_HOME:-}"
# shellcheck disable=SC2034  # only read through its name
AVD_DIR="${ANDROID_AVD_HOME:-}"

setting() { OPT_SET="$OPT_SET$1,"; }
given() { case "$OPT_SET" in *",$1,"*) return 0 ;; esac; return 1; }

# shellcheck disable=SC2034  # some settings are only read through their names
while [[ $# -gt 0 ]]; do
    case $1 in
        --check) ACTION="check"; shift ;;
        --configure) ACTION="configure"; shift ;;
        --status) ACTION="status"; shift ;;
        --uninstall) ACTION="uninstall"; shift ;;
        --dry-run) DRY_RUN=true; shift ;;
        --yes|-y) ASSUME_YES=true; shift ;;
        --ask) FORCE_ASK=true; shift ;;
        --frequency) FREQUENCY="${2:-}"; setting FREQUENCY; shift 2 ;;
        --days|--day) SCHEDULE_DAYS="${2:-}"; setting SCHEDULE_DAYS; shift 2 ;;
        --time) TIME_OF_DAY="${2:-}"; setting TIME_OF_DAY; shift 2 ;;
        --tasks) TASKS="${2:-}"; setting TASKS; shift 2 ;;
        --branch-scope) BRANCH_SCOPE="${2:-}"; setting BRANCH_SCOPE; shift 2 ;;
        --xcode-steps) XCODE_STEPS="${2:-}"; setting XCODE_STEPS; shift 2 ;;
        --xcode-days) XCODE_DAYS="${2:-}"; setting XCODE_DAYS; shift 2 ;;
        --no-close-xcode) CLOSE_XCODE=no; setting CLOSE_XCODE; shift ;;
        --warning) WARNING="${2:-}"; setting WARNING; shift 2 ;;
        --warn-seconds) WARN_SECONDS="${2:-}"; setting WARN_SECONDS; shift 2 ;;
        --idle-minutes) IDLE_MINUTES="${2:-}"; setting IDLE_MINUTES; shift 2 ;;
        --retry-minutes) RETRY_MINUTES="${2:-}"; setting RETRY_MINUTES; shift 2 ;;
        --give-up-hours) GIVE_UP_HOURS="${2:-}"; setting GIVE_UP_HOURS; shift 2 ;;
        --keep-branches) KEEP_BRANCHES="${2:-}"; setting KEEP_BRANCHES; shift 2 ;;
        --keep-worktrees) KEEP_WORKTREES="${2:-}"; setting KEEP_WORKTREES; shift 2 ;;
        --no-notify) NOTIFY=no; setting NOTIFY; shift ;;
        --repo) REPO="${REPO:+$REPO,}${2:-}"; setting REPO; shift 2 ;;
        --keep-simulators) KEEP_SIMULATORS="${2:-}"; setting KEEP_SIMULATORS; shift 2 ;;
        --android-steps) ANDROID_STEPS="${2:-}"; setting ANDROID_STEPS; shift 2 ;;
        --android-days) ANDROID_DAYS="${2:-}"; setting ANDROID_DAYS; shift 2 ;;
        --keep-emulators) KEEP_EMULATORS="${2:-}"; setting KEEP_EMULATORS; shift 2 ;;
        --flutter-steps) FLUTTER_STEPS="${2:-}"; setting FLUTTER_STEPS; shift 2 ;;
        --flutter-days) FLUTTER_DAYS="${2:-}"; setting FLUTTER_DAYS; shift 2 ;;
        --projects) PROJECT_DIRS="${2:-}"; setting PROJECT_DIRS; shift 2 ;;
        --rn-steps) RN_STEPS="${2:-}"; setting RN_STEPS; shift 2 ;;
        --rn-days) RN_DAYS="${2:-}"; setting RN_DAYS; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

# Questions are asked in a terminal, or when --ask says to read answers from input.
if [ "$ASSUME_YES" != true ] && { [ -t 0 ] || [ "$FORCE_ASK" = true ]; }; then INTERACTIVE=true; fi

PLIST="$AGENTS_DIR/$LABEL.plist"
RETRY_PLIST="$AGENTS_DIR/$RETRY_LABEL.plist"
DOMAIN="gui/$(id -u)"
launchctl_run() { [ "${BB_SKIP_LAUNCHCTL:-}" = "1" ] && return 0; launchctl "$@"; }

# --- Small helpers --------------------------------------------------------------

say() { printf '%s\n' "$*"; }
ok() { printf '  ✅ %s\n' "$*"; }
warn() { printf '  ⚠️  %s\n' "$*"; }
bad() { printf '  ❌ %s\n' "$*"; }
note() { printf '     %s\n' "$*"; }
to_fix() { note "To fix: $*"; }
has() { command -v "$1" >/dev/null 2>&1; }
in_list() { case ",$2," in *",$1,"*) return 0 ;; esac; return 1; }
drop_from_list() { local out="" item; for item in ${2//,/ }; do [ "$item" = "$1" ] || out="$out,$item"; done; echo "${out#,}"; }

# ask_text "Question" default  -> REPLY.  Without questions the default is used.
ask_text() {
    REPLY="$2"
    [ "$INTERACTIVE" = true ] || return 0
    printf '%s [%s]: ' "$1" "$2"
    local line=""; read -r line || line=""
    [ -n "$line" ] && REPLY="$line"
    return 0
}
# ask_yes "Question" y|n  -> 0 for yes, 1 for no.
ask_yes() {
    local default="$2" line=""
    if [ "$INTERACTIVE" != true ]; then [ "$default" = "y" ]; return; fi
    printf '%s [%s]: ' "$1" "$([ "$default" = y ] && echo 'Y/n' || echo 'y/N')"
    read -r line || line=""
    case "$line" in y|Y|yes|Yes) return 0 ;; n|N|no|No) return 1 ;; esac
    [ "$default" = "y" ]
}
# ask_choice "Question" default "a|b|c"  -> REPLY, one of the choices.
ask_choice() {
    ask_text "$1 ($3)" "$2"
    case "|$3|" in *"|$REPLY|"*) ;; *) echo "     '$REPLY' is not one of $3; using $2."; REPLY="$2" ;; esac
}

# The saved settings, if the schedule was installed before, become the new defaults.
saved() { sed -n "s/^$1=//p" "$CONFIG_FILE" 2>/dev/null | tail -n 1; }
load_saved_settings() {
    [ -f "$CONFIG_FILE" ] || return 0
    local key value
    for key in FREQUENCY SCHEDULE_DAYS TIME_OF_DAY TASKS BRANCH_SCOPE XCODE_STEPS XCODE_DAYS CLOSE_XCODE WARNING \
               WARN_SECONDS IDLE_MINUTES RETRY_MINUTES GIVE_UP_HOURS KEEP_BRANCHES KEEP_WORKTREES KEEP_SIMULATORS NOTIFY REPO \
               ANDROID_STEPS ANDROID_DAYS KEEP_EMULATORS GRADLE_HOME_DIR ANDROID_SDK_DIR AVD_DIR \
               FLUTTER_STEPS FLUTTER_DAYS PROJECT_DIRS RN_STEPS RN_DAYS; do
        given "$key" && continue
        value="$(saved "$key")"
        [ -n "$value" ] && printf -v "$key" '%s' "$value"
    done
    return 0
}

# --- Detecting this Mac ---------------------------------------------------------

MACOS_VERSION=""; MACOS_MAJOR=0; GIT_OK=false; HAS_GH=false; GH_AUTHED=false; HAS_XCODE=false
HAS_DERIVED=false; HAS_BREW=false; HAS_ORIGIN=false; CAN_GIT=false; MISSING_CORE=""

# Keeps the paths that are git repositories (BAD_REPOS lists the others) and notes whether all have an origin.
BAD_REPOS=""
check_repos() {
    local repo valid="" repos=()
    CAN_GIT=false; HAS_ORIGIN=true; BAD_REPOS=""
    IFS=',' read -r -a repos <<< "$REPO"
    for repo in ${repos[@]+"${repos[@]}"}; do
        [ -n "$repo" ] || continue
        if [ "$GIT_OK" = true ] && [ -d "$repo" ] && git -C "$repo" rev-parse --git-dir >/dev/null 2>&1; then
            valid="${valid:+$valid,}$repo"; CAN_GIT=true
            git -C "$repo" remote get-url origin >/dev/null 2>&1 || HAS_ORIGIN=false
        else BAD_REPOS="${BAD_REPOS:+$BAD_REPOS, }$repo"; fi
    done
    REPO="$valid"
    [ "$CAN_GIT" = true ] || HAS_ORIGIN=false
}

# Any copy of Xcode counts: Xcode.app, Xcode-beta.app, Xcode_26.app, or the selected one wherever it is.
find_xcode() {
    local app
    if [ -n "${BB_XCODE_APP:-}" ]; then [ -d "$BB_XCODE_APP" ] && return 0
    else for app in /Applications/Xcode*.app "$HOME"/Applications/Xcode*.app; do [ -d "$app/Contents/Developer" ] && return 0; done; fi
    has xcode-select && xcode-select -p 2>/dev/null | grep '\.app/Contents/Developer' >/dev/null
}

# " (2 copies: Xcode, Xcode-beta)" when more than one is in the Applications folders.
xcode_names() {
    local app names="" n=0
    for app in "${BB_APPS_DIR:-/Applications}"/Xcode*.app "$HOME"/Applications/Xcode*.app; do
        [ -d "$app/Contents/Developer" ] || continue
        app="${app##*/}"; names="$names, ${app%.app}"; n=$((n + 1))
    done
    [ "$n" -gt 1 ] && echo " ($n copies: ${names#, }; all are covered)"
}

detect() {
    MACOS_VERSION="$(sw_vers -productVersion 2>/dev/null || echo unknown)"
    MACOS_MAJOR="${MACOS_VERSION%%.*}"; case "$MACOS_MAJOR" in ''|*[!0-9]*) MACOS_MAJOR=0 ;; esac
    MISSING_CORE=""
    local tool
    for tool in "${CORE_TOOLS[@]}"; do has "$tool" || MISSING_CORE="$MISSING_CORE $tool"; done
    has git && GIT_OK=true
    has brew && HAS_BREW=true
    has gh && HAS_GH=true
    [ "$HAS_GH" = true ] && gh auth status >/dev/null 2>&1 && GH_AUTHED=true
    if find_xcode; then HAS_XCODE=true; fi
    [ -d "$HOME/Library/Developer/Xcode/DerivedData" ] && HAS_DERIVED=true
    # Repositories: flags, the saved ones, or the repository you are in now (its main checkout).
    if [ -z "$REPO" ] && [ "$GIT_OK" = true ]; then
        REPO="$(git -C "$PWD" worktree list --porcelain 2>/dev/null | awk '/^worktree / { sub(/^worktree /, ""); print; exit }')"
        [ "$REPO" = "$ROOT_DIR" ] && REPO=""      # running the installer from this tool's own folder
    fi
    check_repos
}

report() {
    say "Checking this Mac"
    if [ "$MACOS_MAJOR" -ge "$MIN_MACOS" ]; then ok "macOS $MACOS_VERSION"
    else
        bad "macOS $MACOS_VERSION: version $MIN_MACOS or newer is needed (launchd and the notification tools)"
        to_fix "update macOS in System Settings > General > Software Update"
    fi
    if [ -z "$MISSING_CORE" ]; then ok "System tools: ${CORE_TOOLS[*]}"
    else
        bad "Missing tools:$MISSING_CORE"
        to_fix "these come with macOS; check that PATH includes /usr/bin:/bin:/usr/sbin:/sbin"
    fi
    if [ "$GIT_OK" = true ]; then ok "git $(git --version | awk '{print $3}')"
    else bad "git is not installed"; to_fix "xcode-select --install"; fi
    if [ "$CAN_GIT" = true ]; then ok "Git repositories: ${REPO//,/, }"
    else
        warn "No git repository found: worktree and branch cleanup are unavailable"
        to_fix "add one in the app under Settings, or run: buildbroom configure --repo /path/to/project"
    fi
    if [ -n "$BAD_REPOS" ]; then
        warn "Not a git repository, left out: $BAD_REPOS"
        to_fix "remove it in Settings, or give the right folder: buildbroom configure --repo /path/to/project"
    fi
    if [ "$CAN_GIT" = true ] && [ "$HAS_ORIGIN" != true ]; then
        warn "A repository has no 'origin' remote: branch cleanup needs it"
        to_fix "in that repository run: git remote add origin <its GitHub address>"
    fi
    if [ "$HAS_GH" = true ] && [ "$GH_AUTHED" = true ]; then ok "GitHub CLI (gh), signed in"
    elif [ "$HAS_GH" = true ]; then
        warn "GitHub CLI (gh) is installed but not signed in: branch cleanup needs it"
        to_fix "gh auth login"
    else
        warn "GitHub CLI (gh) is not installed: branch cleanup needs it to read pull request states"
        to_fix "brew install gh (or download it from https://cli.github.com), then: gh auth login"
    fi
    if [ "$HAS_XCODE" = true ]; then ok "Xcode found$(xcode_names)"
    else
        warn "Xcode not found: Xcode cleanup is unavailable"
        to_fix "install Xcode from the App Store. Ignore this if you do not build for Apple devices"
    fi
    if [ "$HAS_XCODE" = true ] && [ "$HAS_DERIVED" != true ]; then note "No DerivedData folder yet; there is nothing to clean until Xcode has built something."; fi
    if launchctl_run print "$DOMAIN" >/dev/null 2>&1 || [ "${BB_SKIP_LAUNCHCTL:-}" = "1" ]; then ok "You are logged in to a desktop session (launchd agents can run)"
    else
        bad "No desktop session found for this user: launchd agents only run while you are logged in"
        to_fix "log in to this Mac's desktop and run the check again"
    fi
}

# --- Fixing what is missing -----------------------------------------------------

fix_prerequisites() {
    if [ "$GIT_OK" != true ] && [ "$INTERACTIVE" = true ] && has xcode-select; then
        if ask_yes "git is missing. Install the Xcode command line tools now (a window opens)?" y; then
            xcode-select --install 2>/dev/null; say "     Finish that installer, then run this script again."; exit 1
        fi
    fi
    if [ "$CAN_GIT" = true ] && [ "$HAS_GH" != true ] && in_list branches "$(wanted_tasks)"; then
        if [ "$HAS_BREW" = true ] && ask_yes "Install the GitHub CLI with Homebrew (brew install gh)?" y; then
            brew install gh && HAS_GH=true
        elif [ "$HAS_BREW" != true ] && [ "$INTERACTIVE" = true ]; then
            note "Install it from https://cli.github.com (or install Homebrew first), then run this script again to add branch cleanup."
        fi
    fi
    if [ "$HAS_GH" = true ] && [ "$GH_AUTHED" != true ] && [ "$INTERACTIVE" = true ]; then
        if ask_yes "Sign in to GitHub now (gh auth login)?" y; then gh auth login && gh auth status >/dev/null 2>&1 && GH_AUTHED=true; fi
    fi
    return 0
}

# What this Mac can do, as a task list.
available_tasks() {
    local out=""
    if [ "$CAN_GIT" = true ]; then out="worktrees"; fi
    if [ "$CAN_GIT" = true ] && [ "$HAS_ORIGIN" = true ] && [ "$HAS_GH" = true ] && [ "$GH_AUTHED" = true ]; then out="$out,branches"; fi
    if [ "$HAS_XCODE" = true ]; then out="$out,xcode"; fi
    if find_android; then out="$out,android"; fi
    if find_flutter; then out="$out,flutter"; fi
    if has node || has pod; then out="$out,react-native"; fi
    echo "${out#,}"
}
# Any trace of Android development: the SDK, Gradle or Android Studio.
find_android() {
    [ -d "${ANDROID_SDK_DIR:-$HOME/Library/Android/sdk}" ] || [ -d "${GRADLE_HOME_DIR:-$HOME/.gradle}" ] ||
        ls -d "$HOME"/Library/Caches/Google/AndroidStudio* >/dev/null 2>&1
}

find_flutter() { has flutter || has dart || [ -d "${PUB_CACHE:-$HOME/.pub-cache}" ]; }

# The tasks asked for (a flag, a saved choice, or everything), before checking what is possible.
wanted_tasks() { echo "${TASKS:-worktrees,branches,xcode}"; }

# --- Checks that need you --------------------------------------------------------

open_settings() { [ "$INTERACTIVE" = true ] && has open && open "$1" >/dev/null 2>&1; return 0; }

test_notification() {
    local way who
    [ "$NOTIFY" = "yes" ] || return 0
    ask_yes "Send a test notification now?" y || return 0
    way="$(bash "$SCRIPT_DIR/notify.sh" "BuildBroom test" "If you can read this, notifications work.")"
    if ask_yes "Did a notification appear?" y; then return 0; fi
    who="Script Editor"; [ "$way" = app ] && who="BuildBroom"
    warn "These notifications are listed under '$who'. Turn them on:"
    note "System Settings > Notifications > $who > Allow Notifications"
    open_settings "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
    ask_yes "Try the test again after changing it?" y && bash "$SCRIPT_DIR/notify.sh" "BuildBroom test" "Second test." >/dev/null
    ask_yes "Did it appear this time?" y || warn "Continuing without a working notification; the run still happens and is logged."
    return 0
}

test_warning() {
    in_list xcode "$TASKS" && [ "$CLOSE_XCODE" = "yes" ] && [ "$WARNING" = "fullscreen" ] || return 0
    ask_yes "Show a 5 second preview of the full-screen warning?" y || return 0
    osascript -l JavaScript "$SCRIPT_DIR/warning.js" 5 "Preview: this is what you see before Xcode closes." >/dev/null 2>&1
    if ask_yes "Did it cover the screen and count down?" y; then return 0; fi
    warn "The full-screen warning did not show. A notification and a wait will be used instead."
    WARNING=notification
    return 0
}

test_automation() {
    [ "$HAS_XCODE" = true ] && in_list xcode "$TASKS" && [ "$CLOSE_XCODE" = "yes" ] || return 0
    if ! pgrep -x Xcode >/dev/null 2>&1; then
        note "Closing Xcode needs one permission (Automation) that macOS can only ask while Xcode is open."
        note "Open Xcode and run this script with --check again to confirm it."; return 0
    fi
    local out
    if out="$(osascript -e 'tell application id "com.apple.dt.Xcode" to get version' 2>&1)"; then ok "Allowed to ask Xcode to quit"
    else
        warn "Not allowed to control Xcode yet ($out)"
        note "System Settings > Privacy & Security > Automation: allow this terminal (or osascript) to control Xcode."
        open_settings "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
    fi
    return 0
}

# --- Choosing settings ----------------------------------------------------------

valid_time() { case "$1" in [0-9]:[0-5][0-9]|[01][0-9]:[0-5][0-9]|2[0-3]:[0-5][0-9]) return 0 ;; esac; return 1; }
valid_days() {
    local d
    case "$FREQUENCY" in
        weekly) for d in ${1//,/ }; do case "$d" in [0-6]) ;; *) return 1 ;; esac; done; [ -n "$1" ] ;;
        monthly) case "$1" in [1-9]|1[0-9]|2[0-8]) return 0 ;; esac; return 1 ;;
        *) return 0 ;;
    esac
}
valid_number() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ "$1" -ge "${2:-0}" ]; }

# --- Choosing git repositories ----------------------------------------------------

# Git repositories found in the usual project folders (main checkouts only, at most 15).
find_repositories() {
    local base dir
    for base in "$HOME/Projects" "$HOME/Developer" "$HOME/Code" "$HOME/dev" "$HOME/src" "$HOME/Sites" "$HOME/Documents"; do
        [ -d "$base" ] || continue
        find "$base" -maxdepth 4 \( -name node_modules -o -name .build -o -name Pods -o -name Library -o -name worktrees -o -name .claude \) -prune \
            -o -name .git -type d -print 2>/dev/null
    done | while read -r dir; do dirname "$dir"; done | awk '!seen[$0]++' | grep -v "^$ROOT_DIR\$" | head -15
}

# Turns what the user typed or dragged into a folder into a plain path: quotes, backslashes and ~ handled.
clean_path() {
    local p="$1"
    p="${p#"${p%%[![:space:]]*}"}"; p="${p%"${p##*[![:space:]]}"}"
    case "$p" in \'*\') p="${p#\'}"; p="${p%\'}" ;; \"*\") p="${p#\"}"; p="${p%\"}" ;; esac
    p="$(printf '%s' "$p" | sed 's/\\\(.\)/\1/g')"
    # shellcheck disable=SC2088  # a literal ~ typed by the user is matched here
    case "$p" in "~") p="$HOME" ;; "~/"*) p="$HOME/${p#\~/}" ;; esac
    printf '%s' "${p%/}"
}

choose_repositories() {
    local candidates=() selected=() i n item line token path
    # Found repositories, plus the ones already chosen (flags, saved settings, the folder you are in).
    IFS=',' read -r -a selected <<< "$REPO"
    for item in ${selected[@]+"${selected[@]}"}; do candidates+=("$item"); done
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        in_list "$item" "$(IFS=,; echo "${candidates[*]-}")" || candidates+=("$item")
    done < <(find_repositories)

    say; say "Which git repositories should BuildBroom clean?"
    say "It removes merged worktrees on schedule. Merged branches are only deleted when you pick them."
    while true; do
        say
        if [ "${#candidates[@]}" -eq 0 ]; then
            say "  No git repositories found in your usual project folders."
        else
            i=0
            for item in "${candidates[@]}"; do
                i=$((i + 1))
                printf '  %2d) [%s] %s\n' "$i" "$(in_list "$item" "$(IFS=,; echo "${selected[*]-}")" && echo x || echo ' ')" "$item"
            done
        fi
        say
        say "  Type numbers to switch them on or off (for example 1,3), 'all' or 'none',"
        say "  or type or drag a folder here to add it. Press Return when the [x] list is right."
        printf '> '
        line=""; read -r line || line=""
        [ -n "$line" ] || break
        case "$line" in
            none) selected=() ;;
            all) selected=(${candidates[@]+"${candidates[@]}"}) ;;
            *[!0-9,\ ]*)
                path="$(clean_path "$line")"
                if [ -d "$path" ] && git -C "$path" rev-parse --git-dir >/dev/null 2>&1; then
                    path="$(git -C "$path" worktree list --porcelain 2>/dev/null | awk '/^worktree / { sub(/^worktree /, ""); print; exit }')"
                    in_list "$path" "$(IFS=,; echo "${candidates[*]-}")" || candidates+=("$path")
                    in_list "$path" "$(IFS=,; echo "${selected[*]-}")" || selected+=("$path")
                else warn "'$path' is not a git repository (a folder with a .git inside). Try again."; fi ;;
            *)
                n=${#candidates[@]}
                for token in ${line//,/ }; do
                    if [ "$token" -ge 1 ] && [ "$token" -le "$n" ]; then
                        item="${candidates[$((token - 1))]}"
                        if in_list "$item" "$(IFS=,; echo "${selected[*]-}")"; then
                            local keep=() s2; for s2 in "${selected[@]}"; do [ "$s2" = "$item" ] || keep+=("$s2"); done
                            selected=(${keep[@]+"${keep[@]}"})
                        else selected+=("$item"); fi
                    else warn "$token is not in the list."; fi
                done ;;
        esac
    done
    REPO="$(IFS=,; echo "${selected[*]-}")"
    check_repos
    [ -n "$BAD_REPOS" ] && warn "Not a git repository, left out: $BAD_REPOS"
    return 0
}

choose_settings() {
    local avail wanted task
    if ! given REPO && [ "$INTERACTIVE" = true ] && { in_list worktrees "$(wanted_tasks)" || in_list branches "$(wanted_tasks)"; }; then
        choose_repositories
    fi
    avail="$(available_tasks)"
    # Tasks: only what this Mac can do, and only from what was asked for.
    if given TASKS || [ -n "$TASKS" ]; then wanted="$TASKS"; else
        # The newer platforms are offered in questions, but never switched on by themselves.
        wanted="$(drop_from_list react-native "$(drop_from_list flutter "$(drop_from_list android "$avail")")")"
        if [ "$INTERACTIVE" = true ]; then
            for task in android flutter react-native; do in_list "$task" "$avail" && wanted="$wanted,$task"; done
        fi
    fi
    local wanted_saved="$TASKS"
    TASKS=""
    for task in worktrees branches xcode android flutter react-native; do
        if ! in_list "$task" "$avail"; then
            in_list "$task" "$wanted" && warn "Leaving out '$task': not available on this Mac (see above)."
            continue
        fi
        in_list "$task" "$wanted" || continue
        if given TASKS || [ "$INTERACTIVE" != true ]; then TASKS="$TASKS,$task"
        else
            case "$task" in
                worktrees) ask_yes "Remove git worktrees whose branch is already in main?" y && TASKS="$TASKS,$task" ;;
                branches) ask_yes "Check for merged branches, so you can choose which to delete?" y && TASKS="$TASKS,$task" ;;
                xcode) ask_yes "Clean old Xcode files (DerivedData, device symbols, caches)?" y && TASKS="$TASKS,$task" ;;
                android) ask_yes "Clean Android leftovers (old Gradle versions and caches)?" "$(case ",$wanted_saved," in *,android,*) echo y ;; *) echo n ;; esac)" && TASKS="$TASKS,$task" ;;
                flutter) ask_yes "Clean build folders of Flutter projects you have not worked on lately?" "$(case ",$wanted_saved," in *,flutter,*) echo y ;; *) echo n ;; esac)" && TASKS="$TASKS,$task" ;;
                react-native) ask_yes "Clean build output of React Native projects you have not worked on lately?" "$(case ",$wanted_saved," in *,react-native,*) echo y ;; *) echo n ;; esac)" && TASKS="$TASKS,$task" ;;
            esac
        fi
    done
    TASKS="${TASKS#,}"
    if [ -z "$TASKS" ]; then bad "Nothing to clean on this Mac. Fix the points above and run this script again."; exit 1; fi

    given FREQUENCY || { ask_choice "How often should it run?" "$FREQUENCY" "daily|weekly|monthly"; FREQUENCY="$REPLY"; }
    case "$FREQUENCY" in daily|weekly|monthly) ;; *) bad "--frequency must be daily, weekly or monthly"; exit 1 ;; esac
    if [ "$FREQUENCY" = "weekly" ] && ! given SCHEDULE_DAYS; then
        [ "$SCHEDULE_DAYS" = "" ] && SCHEDULE_DAYS=0
        ask_text "Which weekdays? (0 = Sunday, 1 = Monday ... 6 = Saturday; several: 1,4)" "$SCHEDULE_DAYS"; SCHEDULE_DAYS="$REPLY"
    elif [ "$FREQUENCY" = "monthly" ] && ! given SCHEDULE_DAYS; then
        case "$SCHEDULE_DAYS" in [1-9]|1[0-9]|2[0-8]) ;; *) SCHEDULE_DAYS=1 ;; esac
        ask_text "Which day of the month? (1 to 28)" "$SCHEDULE_DAYS"; SCHEDULE_DAYS="$REPLY"
    fi
    valid_days "$SCHEDULE_DAYS" || { bad "--days is not valid for a $FREQUENCY schedule: $SCHEDULE_DAYS"; exit 1; }
    given TIME_OF_DAY || { ask_text "At what time? (24 hour clock, HH:MM)" "$TIME_OF_DAY"; TIME_OF_DAY="$REPLY"; }
    valid_time "$TIME_OF_DAY" || { bad "--time must look like 10:00 (got '$TIME_OF_DAY')"; exit 1; }
    TIME_OF_DAY="$(printf '%02d:%02d' "$((10#${TIME_OF_DAY%%:*}))" "$((10#${TIME_OF_DAY##*:}))")"

    if in_list branches "$TASKS"; then
        given BRANCH_SCOPE || { ask_choice "Branches: list local, remote or both?" "$BRANCH_SCOPE" "local|remote|both"; BRANCH_SCOPE="$REPLY"; }
        case "$BRANCH_SCOPE" in local|remote|both) ;; *) bad "--branch-scope must be local, remote or both"; exit 1 ;; esac
    fi
    if in_list xcode "$TASKS"; then
        given XCODE_STEPS || {
            [ "$INTERACTIVE" = true ] && say "Xcode files: 'all' also clears compiler and package caches (the next build is slower once), and documentation and logs of older Xcode versions."
            ask_text "Which steps? all, default, or a list like simulators,derived-data,device-support" "$XCODE_STEPS"; XCODE_STEPS="$REPLY"; }
        case "$XCODE_STEPS" in *[!a-z,-]*) bad "--xcode-steps has an unknown character"; exit 1 ;; esac
        given CLOSE_XCODE || { ask_yes "May it close Xcode when you are away (after a warning)?" y && CLOSE_XCODE=yes || CLOSE_XCODE=no; }
        if [ "$CLOSE_XCODE" = "yes" ]; then
            given WARNING || { ask_choice "Warning before Xcode closes" "$WARNING" "fullscreen|notification|none"; WARNING="$REPLY"; }
        fi
    fi
    if in_list android "$TASKS"; then
        given ANDROID_STEPS || {
            [ "$INTERACTIVE" = true ] && say "Android: 'emulators' also removes the apps and data on unused emulators."
            ask_text "Which steps? all, or a list from gradle,studio-caches,emulators,system-images" "$ANDROID_STEPS"; ANDROID_STEPS="$REPLY"; }
        case "$ANDROID_STEPS" in *[!a-z,-]*) bad "--android-steps has an unknown character"; exit 1 ;; esac
    fi
    if in_list react-native "$TASKS"; then
        given RN_STEPS || { ask_text "React Native steps? all, or a list from build,dependencies,metro-cache,package-caches" "$RN_STEPS"; RN_STEPS="$REPLY"; }
        case "$RN_STEPS" in *[!a-z,-]*) bad "--rn-steps has an unknown character"; exit 1 ;; esac
        in_list flutter "$TASKS" || given PROJECT_DIRS || { ask_text "Folders that hold your React Native projects, comma separated" "${PROJECT_DIRS:-${REPO:-$HOME/Projects}}"; PROJECT_DIRS="$REPLY"; }
    fi
    if in_list flutter "$TASKS"; then
        given FLUTTER_STEPS || { ask_text "Flutter steps? build, pub-cache or all" "$FLUTTER_STEPS"; FLUTTER_STEPS="$REPLY"; }
        case "$FLUTTER_STEPS" in *[!a-z,-]*) bad "--flutter-steps has an unknown character"; exit 1 ;; esac
        given PROJECT_DIRS || { ask_text "Folders that hold your Flutter or React Native projects, comma separated" "${PROJECT_DIRS:-${REPO:-$HOME/Projects}}"; PROJECT_DIRS="$REPLY"; }
    fi
    given NOTIFY || { ask_yes "Show a notification when it starts and finishes?" y && NOTIFY=yes || NOTIFY=no; }

    # Timing details are asked only when you want them.
    if [ "$INTERACTIVE" = true ] && ! given IDLE_MINUTES && ask_yes "Change the advanced timing (away time, countdown, retries)?" n; then
        if in_list xcode "$TASKS"; then
            ask_text "Simulator names the Xcode step must never remove, comma separated" "${KEEP_SIMULATORS:-none}"
            KEEP_SIMULATORS="$REPLY"; [ "$KEEP_SIMULATORS" = "none" ] && KEEP_SIMULATORS=""
        fi
        ask_text "Minutes you must be away from the Mac before Xcode may close" "$IDLE_MINUTES"; IDLE_MINUTES="$REPLY"
        ask_text "Seconds of countdown in the warning" "$WARN_SECONDS"; WARN_SECONDS="$REPLY"
        ask_text "Minutes between retries while it waits" "$RETRY_MINUTES"; RETRY_MINUTES="$REPLY"
        ask_text "Hours before a waiting run gives up for the period" "$GIVE_UP_HOURS"; GIVE_UP_HOURS="$REPLY"
    fi
    valid_number "$IDLE_MINUTES" 0 || { bad "--idle-minutes needs a number"; exit 1; }
    valid_number "$WARN_SECONDS" 0 || { bad "--warn-seconds needs a number"; exit 1; }
    valid_number "$RETRY_MINUTES" 1 || { bad "--retry-minutes needs a number of 1 or more"; exit 1; }
    valid_number "$GIVE_UP_HOURS" 1 || { bad "--give-up-hours needs a number of 1 or more"; exit 1; }
    valid_number "$FLUTTER_DAYS" 0 || { bad "--flutter-days needs a number"; exit 1; }
    valid_number "$RN_DAYS" 0 || { bad "--rn-days needs a number"; exit 1; }
    valid_number "$ANDROID_DAYS" 0 || { bad "--android-days needs a number"; exit 1; }
    valid_number "$XCODE_DAYS" 0 || { bad "--xcode-days needs a number"; exit 1; }
    case "$WARNING" in fullscreen|notification|none) ;; *) bad "--warning must be fullscreen, notification or none"; exit 1 ;; esac
}

describe_schedule() {
    local days=(Sunday Monday Tuesday Wednesday Thursday Friday Saturday) d out=""
    case "$FREQUENCY" in
        daily) echo "every day at $TIME_OF_DAY" ;;
        weekly) for d in ${SCHEDULE_DAYS//,/ }; do out="$out, ${days[$d]}"; done; echo "every ${out#, } at $TIME_OF_DAY" ;;
        monthly) echo "on day $SCHEDULE_DAYS of every month at $TIME_OF_DAY" ;;
    esac
}

write_config() {
    # One KEY=value per line, read as text by the cleanup script. A value never holds a line break.
    local key value
    for key in FREQUENCY SCHEDULE_DAYS TIME_OF_DAY TASKS BRANCH_SCOPE XCODE_STEPS XCODE_DAYS CLOSE_XCODE WARNING \
               WARN_SECONDS IDLE_MINUTES RETRY_MINUTES GIVE_UP_HOURS KEEP_BRANCHES KEEP_WORKTREES KEEP_SIMULATORS NOTIFY REPO \
               ANDROID_STEPS ANDROID_DAYS KEEP_EMULATORS GRADLE_HOME_DIR ANDROID_SDK_DIR AVD_DIR \
               FLUTTER_STEPS FLUTTER_DAYS PROJECT_DIRS RN_STEPS RN_DAYS; do
        value="${!key}"; value="${value//$'\n'/ }"
        printf '%s=%s\n' "$key" "$value"
    done
}

# --- launchd --------------------------------------------------------------------

calendar_entries() {
    local h m d
    h="${TIME_OF_DAY%%:*}"; m="${TIME_OF_DAY##*:}"; h=$((10#$h)); m=$((10#$m))
    case "$FREQUENCY" in
        daily) printf '        <dict>\n            <key>Hour</key>\n            <integer>%s</integer>\n            <key>Minute</key>\n            <integer>%s</integer>\n        </dict>\n' "$h" "$m" ;;
        weekly) for d in ${SCHEDULE_DAYS//,/ }; do
            printf '        <dict>\n            <key>Weekday</key>\n            <integer>%s</integer>\n            <key>Hour</key>\n            <integer>%s</integer>\n            <key>Minute</key>\n            <integer>%s</integer>\n        </dict>\n' "$d" "$h" "$m"
        done ;;
        monthly) printf '        <dict>\n            <key>Day</key>\n            <integer>%s</integer>\n            <key>Hour</key>\n            <integer>%s</integer>\n            <key>Minute</key>\n            <integer>%s</integer>\n        </dict>\n' "$SCHEDULE_DAYS" "$h" "$m" ;;
    esac
}
weekly_schedule() { printf '    <key>StartCalendarInterval</key>\n    <array>\n%s    </array>' "$(calendar_entries)
"; }
retry_schedule() { printf '    <key>StartInterval</key>\n    <integer>%s</integer>' "$((RETRY_MINUTES * 60))"; }

plist_text() {
    local label="$1" mode="$2" schedule="$3"
    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$label</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$SUPPORT_DIR/libexec/run.sh</string>
        <string>$mode</string>
    </array>
$schedule
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/opt/homebrew/bin:/usr/local/bin:/opt/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
    <key>StandardOutPath</key>
    <string>$LOG_DIR/scheduled-cleanup.out</string>
    <key>StandardErrorPath</key>
    <string>$LOG_DIR/scheduled-cleanup.out</string>
    <key>ProcessType</key>
    <string>Background</string>
    <key>LowPriorityIO</key>
    <true/>
</dict>
</plist>
EOF
}

# --- The buildbroom command and the menu bar app ------------------------------

LINK_DIRS=("${BB_BIN_DIR:-/opt/homebrew/bin}" "${BB_BIN_DIR:-/usr/local/bin}" "${BB_BIN_DIR:-$HOME/.local/bin}")
# The first folder that is on PATH and writable; otherwise ~/.local/bin.
link_dir() {
    local d
    if [ -n "${BB_BIN_DIR:-}" ]; then echo "$BB_BIN_DIR"; return; fi
    for d in /opt/homebrew/bin /usr/local/bin "$HOME/.local/bin"; do
        case ":$PATH:" in *":$d:"*) if [ -d "$d" ] && [ -w "$d" ]; then echo "$d"; return; fi ;; esac
    done
    echo "$HOME/.local/bin"
}
COMMAND_NOTE=""; MENU_INSTALLED=false
install_command_link() {
    local dir; dir="$(link_dir)"
    if mkdir -p "$dir" && ln -sf "$SUPPORT_DIR/bin/buildbroom" "$dir/buildbroom"; then
        case ":$PATH:" in *":$dir:"*) ;; *) COMMAND_NOTE="Add $dir to your PATH to use the buildbroom command: export PATH=\"$dir:\$PATH\"" ;; esac
    else warn "Could not link the buildbroom command into $dir"; fi
}
install_menu_agent() {
    [ -d "$APP_PATH" ] || return 0
    cat > "$MENU_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$MENU_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/open</string>
        <string>-a</string>
        <string>$APP_PATH</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
</dict>
</plist>
EOF
    plutil -lint "$MENU_PLIST" >/dev/null || return 0
    launchctl_run bootout "$DOMAIN/$MENU_LABEL" >/dev/null 2>&1 || true
    launchctl_run bootstrap "$DOMAIN" "$MENU_PLIST" >/dev/null 2>&1 || true
    MENU_INSTALLED=true
}

# --- Actions --------------------------------------------------------------------

case "$ACTION" in
    status)
        for l in "$LABEL" "$RETRY_LABEL"; do
            if [ -f "$AGENTS_DIR/$l.plist" ]; then
                loaded="not loaded"; launchctl_run print "$DOMAIN/$l" >/dev/null 2>&1 && loaded="loaded"
                echo "✅ $l: installed, $loaded"
            else echo "➖ $l: not installed"; fi
        done
        [ -d "$SUPPORT_DIR" ] && echo "Scripts: $SUPPORT_DIR" || echo "Scripts: not copied"
        if [ -f "$CONFIG_FILE" ]; then echo; echo "Settings ($CONFIG_FILE):"; sed 's/^/  /' "$CONFIG_FILE"; fi
        if [ -f "$SUPPORT_DIR/libexec/run.sh" ]; then echo; bash "$SUPPORT_DIR/libexec/run.sh" --status; fi
        [ -d "$APP_PATH" ] && echo "Menu bar app: $APP_PATH" || echo "Menu bar app: not installed"
        exit 0 ;;
    uninstall)
        if [ "$DRY_RUN" = true ]; then echo "Would stop and remove: $PLIST, $RETRY_PLIST, $MENU_PLIST, $APP_PATH, the buildbroom command, $SUPPORT_DIR"; exit 0; fi
        for l in "$LABEL" "$RETRY_LABEL" "$MENU_LABEL"; do
            launchctl_run bootout "$DOMAIN/$l" >/dev/null 2>&1 || true
            rm -f "$AGENTS_DIR/$l.plist"
        done
        osascript -e 'tell application "BuildBroom" to quit' >/dev/null 2>&1 || true
        rm -rf "$APP_PATH"
        for d in "${LINK_DIRS[@]}"; do
            if [ -L "$d/buildbroom" ] && [ "$(readlink "$d/buildbroom")" = "$SUPPORT_DIR/bin/buildbroom" ]; then rm -f "$d/buildbroom"; fi
        done
        rm -rf "$SUPPORT_DIR"
        echo "✅ BuildBroom removed. Logs stay in $LOG_DIR."
        exit 0 ;;
esac

load_saved_settings
detect
report
if [ "$ACTION" = "check" ]; then
    say; say "Tasks this Mac can do: $(available_tasks | sed 's/,/, /g; s/^$/none/')"
    if [ -f "$CONFIG_FILE" ]; then say "Installed settings: $CONFIG_FILE"; else say "Not installed yet."; to_fix "buildbroom setup"; fi
    [ -z "$MISSING_CORE" ] && [ "$MACOS_MAJOR" -ge "$MIN_MACOS" ] && [ "$GIT_OK" = true ] && exit 0
    exit 1
fi

# Things that cannot be fixed by this script stop the install here.
if [ "$MACOS_MAJOR" -lt "$MIN_MACOS" ] || [ -n "$MISSING_CORE" ]; then
    say; bad "Fix the points marked ❌ above first."; exit 1
fi
if [ "$ACTION" = "configure" ] && [ ! -f "$CONFIG_FILE" ]; then say; bad "Nothing is installed yet. Run without --configure."; exit 1; fi

say
fix_prerequisites
detect       # again, in case something was installed or signed in
say
choose_settings
if [ "$INTERACTIVE" = true ] && [ "$DRY_RUN" != true ] && [ "${BB_SKIP_LIVE_CHECKS:-}" != "1" ]; then
    say; say "Checking things only you can confirm"
    test_notification; test_warning; test_automation
fi

for f in "${FILES[@]}"; do [ -f "$SCRIPT_DIR/$f" ] || { bad "Missing script: $SCRIPT_DIR/$f"; exit 1; }; done
[ -f "$ROOT_DIR/bin/buildbroom" ] || { bad "Missing script: $ROOT_DIR/bin/buildbroom"; exit 1; }

say
say "Summary"
say "  Runs:      $(describe_schedule)"
say "  Cleans:    $(echo "$TASKS" | sed 's/,/, /g')"
in_list branches "$TASKS" && say "  Branches:  $BRANCH_SCOPE"
if in_list xcode "$TASKS"; then
    say "  Xcode:     steps=$XCODE_STEPS, older than $XCODE_DAYS days; $([ "$CLOSE_XCODE" = yes ] && echo "may close Xcode after a $WARNING warning" || echo "never closes Xcode")"
fi
in_list android "$TASKS" && say "  Android:   steps=$ANDROID_STEPS, older than $ANDROID_DAYS days"
in_list flutter "$TASKS" && say "  Flutter:   steps=$FLUTTER_STEPS, idle $FLUTTER_DAYS days, in ${PROJECT_DIRS:-${REPO:-no folder}}"
in_list react-native "$TASKS" && say "  React Native: steps=$RN_STEPS, idle $RN_DAYS days, in ${PROJECT_DIRS:-${REPO:-no folder}}"
say "  Notices:   $NOTIFY"
say "  Waits:     while a build runs or you used the Mac in the last $IDLE_MINUTES minutes (Xcode open); retries every $RETRY_MINUTES minutes for $GIVE_UP_HOURS hours"
say "  Repositories: ${REPO:-none}"

if [ "$DRY_RUN" = true ]; then
    say; say "Would copy bin/buildbroom and ${FILES[*]} to: $SUPPORT_DIR, and link the buildbroom command into $(link_dir)"
    [ -d "$APP_PATH" ] && say "Would start the menu bar app at login ($APP_PATH)"
    say; say "--- $CONFIG_FILE"; write_config
    say; say "--- $PLIST"; plist_text "$LABEL" "--scheduled" "$(weekly_schedule)"
    say; say "--- $RETRY_PLIST"; plist_text "$RETRY_LABEL" "--retry" "$(retry_schedule)"
    exit 0
fi
if [ "$INTERACTIVE" = true ] && ! ask_yes "Install this?" y; then say "Nothing changed."; exit 0; fi

mkdir -p "$SUPPORT_DIR/bin" "$SUPPORT_DIR/libexec" "$AGENTS_DIR" "$LOG_DIR" || exit 1
# "buildbroom configure" runs the installed copy itself, which has nothing to copy.
if ! [ "$SCRIPT_DIR" -ef "$SUPPORT_DIR/libexec" ]; then
    for f in "${FILES[@]}"; do cp "$SCRIPT_DIR/$f" "$SUPPORT_DIR/libexec/$f" || exit 1; done
    cp "$ROOT_DIR/bin/buildbroom" "$SUPPORT_DIR/bin/buildbroom" || exit 1
fi
chmod +x "$SUPPORT_DIR"/libexec/*.sh "$SUPPORT_DIR/bin/buildbroom"
install_command_link
write_config > "$CONFIG_FILE"
plist_text "$LABEL" "--scheduled" "$(weekly_schedule)" > "$PLIST"
plist_text "$RETRY_LABEL" "--retry" "$(retry_schedule)" > "$RETRY_PLIST"
plutil -lint "$PLIST" "$RETRY_PLIST" >/dev/null || { bad "The plist is not valid."; exit 1; }

for l in "$LABEL" "$RETRY_LABEL"; do
    launchctl_run bootout "$DOMAIN/$l" >/dev/null 2>&1 || true
    launchctl_run bootstrap "$DOMAIN" "$AGENTS_DIR/$l.plist" || { bad "launchctl could not load $l"; exit 1; }
done

install_menu_agent
say
say "✅ Cleanup installed: $(describe_schedule)."
say "   Settings:   $CONFIG_FILE  (change them with --configure, or edit the file)"
say "   Log:        $LOG_DIR/scheduled-cleanup.log"
say "   Try it now: buildbroom run --dry-run"
[ "$MENU_INSTALLED" = true ] && say "   Menu bar:   the BuildBroom icon starts at every login (change settings from its menu)"
[ -n "$COMMAND_NOTE" ] && say "   $COMMAND_NOTE"
[ "$MACOS_MAJOR" -ge 13 ] && say "   macOS may show 'Background Items Added'. Keep it allowed: System Settings > General > Login Items & Extensions."
exit 0
