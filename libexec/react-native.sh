#!/bin/bash

# React Native Cleanup Script
# Finds build output of React Native projects you have not worked on for a while and
# old Metro caches, shows them as a list, and removes them after asking.
#
# Usage:
#   buildbroom react-native --projects ~/code             # in a terminal: list, then ask
#   buildbroom react-native --projects ~/code --dry-run
#   buildbroom react-native --projects ~/a,~/b --apply --yes --days 60
#   buildbroom react-native --projects ~/code --steps all
#
# Steps (--steps, comma separated; default build,metro-cache):
#   build           ios/build, android/build, android/app/build and .expo of idle projects
#                   (ios/build/generated stays: "pod install" writes it)
#   dependencies    node_modules and ios/Pods of idle projects, only with a lock file
#   metro-cache     Metro's temporary caches older than --days
#   package-caches  npm, Yarn and CocoaPods download caches (all projects use them)
#   all             every step above
#
# --projects names folders to search, four levels deep. A project is a package.json
# that depends on react-native. Worked on means any other file in it changed, or the
# folder was written, within --days.
#
# Never touched: your source files, folders holding files tracked by git, lock files,
# and node_modules or Pods that have no lock file to restore them from. Edits you made
# by hand inside node_modules are lost with it (patch-package files are kept).
# Projects and caches are skipped while Metro or a React Native command is running.
#
# Log: ~/Library/Logs/BuildBroom/react-native-cleanup.log

# shellcheck disable=SC2034  # several variables are read by common.sh
set -uo pipefail

DAYS=30
STEPS="build,metro-cache"
LIST_ONLY=false
APPLY=false
ASSUME_YES=false
PROJECTS=""
TEMP_DIR="${TMPDIR:-/tmp}"
LOG_FILE="${BB_CLEANUP_LOG_DIR:-$HOME/Library/Logs/BuildBroom}/react-native-cleanup.log"

usage() { awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "${BASH_SOURCE[0]}"; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --apply) APPLY=true; shift ;;
        --yes|-y) ASSUME_YES=true; shift ;;
        --dry-run) LIST_ONLY=true; shift ;;
        --days) DAYS="${2:-}"; shift 2 ;;
        --steps) STEPS="${2:-}"; shift 2 ;;
        --projects) PROJECTS="${PROJECTS:+$PROJECTS,}${2:-}"; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

case "$DAYS" in ''|*[!0-9]*) echo "❌ --days needs a whole number"; exit 1 ;; esac
[ "$STEPS" = "all" ] && STEPS="build,dependencies,metro-cache,package-caches"
for step in ${STEPS//,/ }; do
    case "$step" in build|dependencies|metro-cache|package-caches) ;; *) echo "❌ Unknown step: $step"; exit 1 ;; esac
done
wanted() { case ",$STEPS," in *",$1,"*) return 0 ;; esac; return 1; }

# shellcheck source=libexec/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

react_native_running() {
    if [ -n "${BB_RN_RUNNING+set}" ]; then [ -n "$BB_RN_RUNNING" ]; return; fi
    pgrep -f '(react-native|expo)(/cli\.js|\.js)? (start|run)' >/dev/null 2>&1
}

# A lock file in the project or, for a workspace, in a folder above it.
has_lock_file() {
    local dir="$1" name
    while [ "$dir" != / ] && [ -n "$dir" ] && [ "$dir" != "$HOME" ]; do
        for name in package-lock.json yarn.lock pnpm-lock.yaml bun.lock bun.lockb; do
            [ -f "$dir/$name" ] && return 0
        done
        dir="$(dirname "$dir")"
    done
    return 1
}

# kind, project, folder inside it
offer() {
    local kind="$1" project="$2" sub="$3" idle
    [ -d "$project/$sub" ] || return 0
    if tracked_by_git "$project" "$sub"; then
        echo "⏭️  Kept, it holds files tracked by git: $project/$sub"
        log "action=KEEP reason=tracked-by-git target=\"$project/$sub\""; return 0
    fi
    idle="$(idle_days "$project/$sub")"
    if [ "$idle" -le "$DAYS" ]; then log "action=KEEP reason=recently-written target=\"$project/$sub\""; return 0; fi
    add "$kind" "$project/$sub" "unused-${idle}d" "$(basename "$project")/$sub"
}

# "pod install" writes ios/build/generated, and Xcode cannot build without it, so it stays.
offer_ios_build() {
    local project="$1" dir
    if [ ! -d "$project/ios/build/generated" ]; then offer rn-build "$project" ios/build; return; fi
    for dir in "$project"/ios/build/*; do
        [ "${dir##*/}" = generated ] || offer rn-build "$project" "ios/build/${dir##*/}"
    done
}

plan_project() {
    local project="$1" sub
    grep -E '"react-native"[[:space:]]*:' "$project/package.json" >/dev/null 2>&1 || return 0
    if worked_on_recently "$project"; then log "action=KEEP reason=recent-changes target=\"$project\""; return 0; fi
    if wanted build; then
        offer_ios_build "$project"
        for sub in android/build android/app/build android/app/.cxx .expo; do offer rn-build "$project" "$sub"; done
    fi
    wanted dependencies || return 0
    if has_lock_file "$project"; then offer rn-dependencies "$project" node_modules
    else echo "⏭️  Kept node_modules, there is no lock file to restore it from: $project"; fi
    [ -f "$project/ios/Podfile.lock" ] && offer rn-dependencies "$project" ios/Pods
}

plan_projects() {
    if [ -z "$PROJECTS" ]; then echo "ℹ️  No project folder given: projects are not searched (--projects <folder>)."; return 0; fi
    local file
    while IFS= read -r file; do
        [ -n "$file" ] && plan_project "${file%/package.json}"
    done < <(find_project_files "$PROJECTS" package.json)
}

plan_metro_cache() {
    usable_dir "${TEMP_DIR%/}" && [ -d "$TEMP_DIR" ] || return 0
    local d idle
    for d in "${TEMP_DIR%/}"/metro-* "${TEMP_DIR%/}"/haste-map-* "${TEMP_DIR%/}"/react-native-packager-cache-*; do
        [ -d "$d" ] && [ -O "$d" ] || continue
        idle="$(idle_days "$d")"
        [ "$idle" -gt "$DAYS" ] && add metro-cache "$d" "unused-${idle}d"
    done
}

plan_package_caches() {
    add package-cache "$HOME/.npm/_cacache" "downloaded-again-when-needed" "npm cache"
    add package-cache "$HOME/Library/Caches/Yarn" "downloaded-again-when-needed" "Yarn cache"
    add package-cache "$HOME/Library/Caches/CocoaPods" "downloaded-again-when-needed" "CocoaPods cache"
}

echo "🧹 BuildBroom React Native Cleanup"
if react_native_running; then
    echo "⏭️  React Native skipped: Metro or a React Native command is running."
    log "action=RUN status=skipped reason=running"; exit 0
fi
{ wanted build || wanted dependencies; } && plan_projects
wanted metro-cache && plan_metro_cache
wanted package-caches && plan_package_caches
finish_cleanup
