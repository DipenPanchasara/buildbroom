#!/bin/bash

# Android Cleanup Script
# Finds Gradle downloads and caches, old Android Studio caches, unused emulators and
# system images, shows them as a list, and removes them after asking. Every removed
# item is written to a log file and to the history.
#
# Usage:
#   buildbroom android                  # in a terminal: list, then ask
#   buildbroom android --dry-run        # list only, delete nothing
#   buildbroom android --apply --yes    # delete, no questions (automation)
#   buildbroom android --steps all --days 60
#   buildbroom android --keep Pixel_9   # protect an emulator (repeat for more)
#
# Steps (--steps, comma separated; default gradle,studio-caches):
#   gradle          Gradle versions and their caches not used for --days
#   studio-caches   caches and indexes of older Android Studio versions
#   emulators       emulators not used for --days, WITH the apps and data on them
#   system-images   system images that no emulator uses
#   all             every step above
#
# Never touched: your projects, the SDK platforms, build tools and NDK, downloaded
# dependencies (modules-2), signing keys and adb keys, and the newest Android Studio.
# A step is skipped while Gradle, Android Studio or an emulator that uses it is running.
#
# Folders, if yours are elsewhere: --gradle-home, --sdk, --avd-home
# (or GRADLE_USER_HOME, ANDROID_HOME, ANDROID_AVD_HOME).
#
# Log: ~/Library/Logs/BuildBroom/android-cleanup.log

set -uo pipefail

DAYS=30
STEPS="gradle,studio-caches"
LIST_ONLY=false
APPLY=false
ASSUME_YES=false
KEEP_NAMES=()
GRADLE_DIR="${GRADLE_USER_HOME:-$HOME/.gradle}"
SDK_DIR="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
AVD_DIR="${ANDROID_AVD_HOME:-${ANDROID_USER_HOME:-$HOME/.android}/avd}"
STUDIO_CACHES="${BB_STUDIO_CACHES_DIR:-$HOME/Library/Caches/Google}"
LOG_DIR="${BB_CLEANUP_LOG_DIR:-$HOME/Library/Logs/BuildBroom}"
LOG_FILE="$LOG_DIR/android-cleanup.log"
RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
# shellcheck source=libexec/history.sh
source "$(dirname "${BASH_SOURCE[0]}")/history.sh"
NOW="$(date +%s)"

usage() { awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "${BASH_SOURCE[0]}"; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --apply) APPLY=true; shift ;;
        --yes|-y) ASSUME_YES=true; shift ;;
        --dry-run) LIST_ONLY=true; shift ;;
        --days) DAYS="${2:-}"; shift 2 ;;
        --steps) STEPS="${2:-}"; shift 2 ;;
        --keep) KEEP_NAMES+=("${2:-}"); shift 2 ;;
        --gradle-home) GRADLE_DIR="${2:-}"; shift 2 ;;
        --sdk) SDK_DIR="${2:-}"; shift 2 ;;
        --avd-home) AVD_DIR="${2:-}"; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

case "$DAYS" in ''|*[!0-9]*) echo "❌ --days needs a whole number"; exit 1 ;; esac
[ "$STEPS" = "all" ] && STEPS="gradle,studio-caches,emulators,system-images"
for step in ${STEPS//,/ }; do
    case "$step" in gradle|studio-caches|emulators|system-images) ;; *) echo "❌ Unknown step: $step"; exit 1 ;; esac
done
wanted() { case ",$STEPS," in *",$1,"*) return 0 ;; esac; return 1; }

# A folder we delete from must be a full path well below the top, never empty or the home folder itself.
usable_dir() {
    case "$1" in ''|/|"$HOME"|"$HOME/") return 1 ;; /*/*) return 0 ;; esac
    return 1
}

# We do not delete anything we cannot write down, so the log must be writable.
if ! mkdir -p "$LOG_DIR" || ! touch "$LOG_FILE"; then echo "❌ Cannot write the log file: $LOG_FILE"; exit 1; fi
log() { printf '%s run=%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$RUN_ID" "$*" >> "$LOG_FILE"; }

PLAN_FILE="$(mktemp)"
trap 'rm -f "$PLAN_FILE"' EXIT
N_PLAN=0; PLAN_KB=0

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
is_running() { # gradle | studio | emulator
    if [ -n "${BB_ANDROID_RUNNING+set}" ]; then case " $BB_ANDROID_RUNNING " in *" $1 "*) return 0 ;; esac; return 1; fi
    case "$1" in
        gradle) pgrep -f 'GradleDaemon|GradleWrapperMain' >/dev/null 2>&1 ;;
        studio) pgrep -f 'Android Studio[^/]*\.app/Contents/MacOS' >/dev/null 2>&1 ;;
        emulator) pgrep -f 'qemu-system|/emulator/emulator' >/dev/null 2>&1 ;;
    esac
}

# kind, path, reason. Only a real folder (not a link) is ever listed.
add() {
    local kind="$1" path="$2" reason="$3" label="${4:-}" size
    [ -d "$path" ] && [ ! -L "$path" ] || return 0
    size="$(size_kb "$path")"; size="${size:-0}"
    N_PLAN=$((N_PLAN + 1)); PLAN_KB=$((PLAN_KB + size))
    printf '%s\t%s\t%s\t%s\t%s\n' "$kind" "$size" "$reason" "${label:-$(basename "$path")}" "$path" >> "$PLAN_FILE"
    log "action=DELETE kind=$kind status=planned size_kb=$size reason=$reason target=\"$path\""
}

plan_gradle() {
    usable_dir "$GRADLE_DIR" && [ -d "$GRADLE_DIR" ] || return 0
    if is_running gradle || is_running studio; then
        echo "⏭️  Gradle skipped: a Gradle daemon or Android Studio is running (stop daemons with: gradle --stop)."
        log "action=STEP name=gradle status=skipped reason=running"; return 0
    fi
    local d version idle cache
    # Caches of one Gradle version each, such as caches/8.9. Gradle writes in them on every build.
    for d in "$GRADLE_DIR"/caches/[0-9]*.[0-9]* "$GRADLE_DIR"/caches/build-cache-1; do
        [ -d "$d" ] || continue
        idle="$(idle_days "$d")"
        [ "$idle" -gt "$DAYS" ] && add gradle-cache "$d" "unused-${idle}d" "Gradle cache $(basename "$d")"
    done
    # Downloaded Gradle versions. Their files do not change when used, so the version's cache decides.
    for d in "$GRADLE_DIR"/wrapper/dists/gradle-*; do
        [ -d "$d" ] || continue
        version="$(basename "$d")"; version="${version#gradle-}"; version="${version%-bin}"; version="${version%-all}"
        idle="$(idle_days "$d")"
        cache="$GRADLE_DIR/caches/$version"
        if [ -d "$cache" ] && [ "$(idle_days "$cache")" -le "$DAYS" ]; then continue; fi
        [ "$idle" -gt "$DAYS" ] && add gradle-wrapper "$d" "unused-${idle}d"
    done
}

plan_studio_caches() {
    [ -d "$STUDIO_CACHES" ] || return 0
    if is_running studio; then
        echo "⏭️  Android Studio caches skipped: Android Studio is running."
        log "action=STEP name=studio-caches status=skipped reason=running"; return 0
    fi
    local d name product key prev="" sub idle
    # Newest version of each product first; it is kept.
    while IFS=$'\t' read -r product key d; do
        if [ "$product" != "$prev" ]; then prev="$product"; continue; fi
        # Only what Studio rebuilds. LocalHistory next to these is your work and stays.
        for sub in caches index; do
            [ -d "$d/$sub" ] || continue
            idle="$(idle_days "$d/$sub")"
            [ "$idle" -gt "$DAYS" ] && add studio-cache "$d/$sub" "older-version" "$(basename "$d")/$sub"
        done
    done < <(for d in "$STUDIO_CACHES"/AndroidStudio*; do
                 [ -d "$d" ] || continue
                 name="$(basename "$d")"; product="${name%%[0-9]*}"
                 key="$(echo "${name#"$product"}" | awk -F. '{ printf "%06d%06d%06d", $1, $2, $3 }')"
                 printf '%s\t%s\t%s\n' "$product" "$key" "$d"
             done | sort -t$'\t' -k1,1 -k2,2r)
}

# Every emulator's folder: the ones registered with a .ini file, and any config found below the folder.
emulator_folders() {
    local ini path
    {
        for ini in "$AVD_DIR"/*.ini; do
            [ -f "$ini" ] || continue
            path="$(tr -d '\r' < "$ini" | sed -n 's/^path=//p' | head -n 1)"
            [ -n "$path" ] && [ -d "$path" ] && echo "$path" || echo "${ini%.ini}.avd"
        done
        find "$AVD_DIR" -maxdepth 3 -name config.ini 2>/dev/null | sed 's|/config.ini$||'
    } | sort -u
}

plan_emulators() {
    usable_dir "$AVD_DIR" && [ -d "$AVD_DIR" ] || return 0
    if is_running emulator; then
        echo "⏭️  Emulators skipped: an emulator is running."
        log "action=STEP name=emulators status=skipped reason=running"; return 0
    fi
    local d name idle
    for d in "$AVD_DIR"/*.avd; do
        [ -d "$d" ] || continue
        name="$(basename "$d" .avd)"
        for keep in ${KEEP_NAMES[@]+"${KEEP_NAMES[@]}"}; do [ "$keep" = "$name" ] && continue 2; done
        idle="$(idle_days "$d")"
        [ "$idle" -gt "$DAYS" ] && add emulator "$d" "unused-${idle}d" "$name"
    done
}

plan_system_images() {
    usable_dir "$SDK_DIR" && [ -d "$SDK_DIR/system-images" ] || return 0
    if is_running emulator; then
        echo "⏭️  System images skipped: an emulator is running."
        log "action=STEP name=system-images status=skipped reason=running"; return 0
    fi
    local used="" folder image d rel idle
    # Without knowing what every emulator uses, no image is removed.
    while IFS= read -r folder; do
        [ -n "$folder" ] || continue
        image="$(tr -d '\r' < "$folder/config.ini" 2>/dev/null | sed -n 's/^image\.sysdir\.1[[:space:]]*=[[:space:]]*//p' | head -n 1)"
        if [ -z "$image" ]; then
            echo "⏭️  System images skipped: cannot tell which image this emulator uses: $folder"
            log "action=STEP name=system-images status=skipped reason=unreadable-emulator folder=\"$folder\""; return 0
        fi
        image="${image%/}"; used="$used|system-images/${image##*system-images/}|"
    done < <(emulator_folders)
    for d in "$SDK_DIR"/system-images/*/*/*; do
        [ -d "$d" ] || continue
        rel="${d#"$SDK_DIR"/}"
        case "$used" in *"|$rel|"*) continue ;; esac
        idle="$(idle_days "$d")"
        [ "$idle" -gt "$DAYS" ] && add system-image "$d" "no-emulator-uses-it" "${rel#system-images/}"
    done
}

FAILED=0; DONE=0; DONE_KB=0
remove_planned() {
    local kind size reason label path
    while IFS=$'\t' read -r kind size reason label path; do
        log "action=DELETE kind=$kind status=started target=\"$path\""
        if [ -L "$path" ] || ! rm -rf -- "$path" || [ -e "$path" ]; then
            log "action=DELETE kind=$kind status=failed target=\"$path\""
            echo "  ❌ failed: $label"; FAILED=$((FAILED + 1)); continue
        fi
        # An emulator is a folder and a small .ini file beside it.
        [ "$kind" = emulator ] && rm -f -- "${path%.avd}.ini"
        log "action=DELETE kind=$kind status=ok size_kb=$size target=\"$path\""
        history_record "${BB_SESSION:-$RUN_ID}" "$kind" "$size" "$label"
        echo "  removed $(human "$size")  $label"; DONE=$((DONE + 1)); DONE_KB=$((DONE_KB + size))
    done < "$PLAN_FILE"
}

echo "🧹 BuildBroom Android Cleanup"
wanted gradle && plan_gradle
wanted studio-caches && plan_studio_caches
# Emulators are listed before images, so an image becomes free only on a later run.
wanted emulators && plan_emulators
wanted system-images && plan_system_images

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
