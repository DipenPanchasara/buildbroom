#!/bin/bash

# Flutter Cleanup Script
# Finds build output in Flutter projects you have not worked on for a while, shows it
# as a list, and removes it after asking. "flutter pub get" and a build bring it back.
#
# Usage:
#   buildbroom flutter --projects ~/code        # in a terminal: list, then ask
#   buildbroom flutter --projects ~/code --dry-run
#   buildbroom flutter --projects ~/a,~/b --apply --yes --days 60
#   buildbroom flutter --steps build,pub-cache
#
# Steps (--steps, comma separated; default build):
#   build       build/ and .dart_tool/ of projects not worked on for --days
#   pub-cache   downloaded packages in ~/.pub-cache (all projects fetch them again)
#   all         both
#
# --projects names folders to search, four levels deep. A project is a pubspec.yaml
# that uses the Flutter SDK. Worked on means any other file in it changed, or it was
# built, within --days.
#
# Never touched: your source files, a build folder that holds files tracked by git,
# the Flutter SDK, and the pub cache while globally activated tools depend on it.
# Everything is skipped while a flutter command is running.
#
# Log: ~/Library/Logs/BuildBroom/flutter-cleanup.log

# shellcheck disable=SC2034  # several variables are read by common.sh
set -uo pipefail

DAYS=30
STEPS="build"
LIST_ONLY=false
APPLY=false
ASSUME_YES=false
PROJECTS=""
PUB_DIR="${PUB_CACHE:-$HOME/.pub-cache}"
LOG_FILE="${BB_CLEANUP_LOG_DIR:-$HOME/Library/Logs/BuildBroom}/flutter-cleanup.log"

usage() { awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "${BASH_SOURCE[0]}"; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --apply) APPLY=true; shift ;;
        --yes|-y) ASSUME_YES=true; shift ;;
        --dry-run) LIST_ONLY=true; shift ;;
        --days) DAYS="${2:-}"; shift 2 ;;
        --steps) STEPS="${2:-}"; shift 2 ;;
        --projects) PROJECTS="${PROJECTS:+$PROJECTS,}${2:-}"; shift 2 ;;
        --pub-cache) PUB_DIR="${2:-}"; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

case "$DAYS" in ''|*[!0-9]*) echo "❌ --days needs a whole number"; exit 1 ;; esac
[ "$STEPS" = "all" ] && STEPS="build,pub-cache"
for step in ${STEPS//,/ }; do
    case "$step" in build|pub-cache) ;; *) echo "❌ Unknown step: $step"; exit 1 ;; esac
done
wanted() { case ",$STEPS," in *",$1,"*) return 0 ;; esac; return 1; }

# shellcheck source=libexec/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

flutter_running() {
    if [ -n "${BB_FLUTTER_RUNNING+set}" ]; then [ -n "$BB_FLUTTER_RUNNING" ]; return; fi
    pgrep -f 'flutter_tools' >/dev/null 2>&1
}

# A file changed within the age limit, not counting what tools generate.
worked_on_recently() {
    local recent
    recent="$(find "$1" \( -name build -o -name .dart_tool -o -name .git -o -name Pods -o -name .gradle -o -name .symlinks -o -name node_modules \) -prune \
        -o -type f ! -name .DS_Store -mtime "-$((DAYS + 1))" -print 2>/dev/null | head -n 1)"
    [ -n "$recent" ]
}

plan_project() {
    local project="$1" sub idle
    grep -E '^[[:space:]]+sdk:[[:space:]]*flutter' "$project/pubspec.yaml" >/dev/null 2>&1 || return 0
    [ -d "$project/build" ] || [ -d "$project/.dart_tool" ] || return 0
    if worked_on_recently "$project"; then log "action=KEEP reason=recent-changes target=\"$project\""; return 0; fi
    # A recent build counts as use too.
    for sub in build .dart_tool; do
        [ -d "$project/$sub" ] && [ "$(idle_days "$project/$sub")" -le "$DAYS" ] && { log "action=KEEP reason=recently-built target=\"$project\""; return 0; }
    done
    for sub in build .dart_tool; do
        [ -d "$project/$sub" ] || continue
        if [ -n "$(git -C "$project" ls-files -- "$sub" 2>/dev/null | head -n 1)" ]; then
            echo "⏭️  Kept, it holds files tracked by git: $project/$sub"
            log "action=KEEP reason=tracked-by-git target=\"$project/$sub\""; continue
        fi
        idle="$(idle_days "$project/$sub")"
        add flutter-build "$project/$sub" "unused-${idle}d" "$(basename "$project")/$sub"
    done
}

plan_build() {
    local folders=() folder pubspec
    IFS=',' read -r -a folders <<< "$PROJECTS"
    if [ -z "$PROJECTS" ]; then echo "ℹ️  No project folder given: build output is not searched for (--projects <folder>)."; return 0; fi
    while IFS= read -r pubspec; do
        [ -n "$pubspec" ] && plan_project "${pubspec%/pubspec.yaml}"
    done < <(for folder in ${folders[@]+"${folders[@]}"}; do
                 # shellcheck disable=SC2088  # a literal ~ typed into the settings is matched here
                 case "$folder" in ("~/"*) folder="$HOME/${folder#\~/}" ;; esac
                 folder="${folder%/}"
                 [ -d "$folder" ] || { echo "⚠️  Folder not found: $folder" >&2; continue; }
                 find "$folder" -maxdepth 5 \( -name build -o -name node_modules -o -name Pods -o -name Library -o -name '.?*' \) -prune \
                     -o -name pubspec.yaml -print 2>/dev/null
             done | sort -u)
}

plan_pub_cache() {
    usable_dir "$PUB_DIR" && [ -d "$PUB_DIR" ] || return 0
    if [ -n "$(ls -A "$PUB_DIR/global_packages" 2>/dev/null)" ]; then
        echo "⏭️  Pub cache kept: tools you activated globally use it (see: dart pub global list)."
        log "action=STEP name=pub-cache status=skipped reason=global-tools"; return 0
    fi
    local sub
    for sub in hosted git; do
        [ -d "$PUB_DIR/$sub" ] && add pub-cache "$PUB_DIR/$sub" "downloaded-again-when-needed" "pub cache: $sub"
    done
}

echo "🧹 BuildBroom Flutter Cleanup"
if flutter_running; then
    echo "⏭️  Flutter skipped: a flutter command is running."
    log "action=RUN status=skipped reason=running"; exit 0
fi
wanted build && plan_build
wanted pub-cache && plan_pub_cache
finish_cleanup
