#!/bin/bash

# Builds a small sample app with the real tools, runs the cleanup on it, and builds it
# again. It deletes real caches in the home folder, so it only runs on a GitHub runner.
#
#   tests/samples/run.sh android|flutter|react-native

set -euo pipefail

[ "${GITHUB_ACTIONS:-}" = true ] || { echo "❌ This deletes real caches. It only runs on a GitHub runner."; exit 1; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLEAN="$ROOT/bin/buildbroom"
WORK="$RUNNER_TEMP/samples"
export BB_CLEANUP_LOG_DIR="$WORK/logs"
mkdir -p "$WORK/logs"

step() { echo; echo "=== $* ==="; }
fail() { echo "❌ $*"; exit 1; }
passed() { echo "✅ $*"; }
# Makes everything look untouched since 2020.
age() { local p; for p in "$@"; do find "$p" -exec touch -h -t 202001010000 {} +; done; }
gone() { local p; for p in "$@"; do [ ! -e "$p" ] || fail "should be removed: $p"; passed "removed: ${p#"$HOME"/}"; done; }
there() { local p; for p in "$@"; do [ -e "$p" ] || fail "should be kept: $p"; passed "kept: ${p#"$HOME"/}"; done; }
says() { case "$1" in *"$2"*) passed "output says: $2" ;; *) fail "output should say: $2" ;; esac; }
# Runs the cleanup and shows what it printed, also keeping it in OUT.
clean() { OUT="$("$CLEAN" "$@" 2>&1)" || { echo "$OUT"; fail "buildbroom $1 failed"; }; echo "$OUT"; }

android_sample() {
    local sdk="${ANDROID_HOME:?}" tools avd image used unused gradle_dir="$HOME/.gradle" agp=9.5.3
    tools="$sdk/cmdline-tools/latest/bin"
    avd="${ANDROID_AVD_HOME:-${ANDROID_USER_HOME:-$HOME/.android}/avd}"
    used="system-images;android-35;default;arm64-v8a"
    unused="system-images;android-34;default;arm64-v8a"

    step "Install two system images and create an emulator on one"
    yes | "$tools/sdkmanager" "$used" "$unused" >/dev/null || true
    for image in "$used" "$unused"; do [ -d "$sdk/${image//;//}" ] || fail "not installed: $image"; done
    echo no | "$tools/avdmanager" create avd --force -n Sample -k "$used" >/dev/null
    [ -f "$avd/Sample.avd/config.ini" ] || fail "no emulator at $avd"

    step "Build a sample app, and a second project on an older Gradle"
    local app="$WORK/app" old="$WORK/old-gradle"
    mkdir -p "$app/app/src/main/java/com/example/sample" "$old"
    cat > "$app/settings.gradle" <<'GRADLE'
pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositories { google(); mavenCentral() } }
rootProject.name = "sample"
include ":app"
GRADLE
    cat > "$app/app/build.gradle" <<GRADLE
plugins { id "com.android.application" version "$agp" }
android {
    namespace "com.example.sample"
    compileSdk 36
    defaultConfig { applicationId "com.example.sample"; minSdk 24; targetSdk 36 }
}
GRADLE
    echo '<manifest xmlns:android="http://schemas.android.com/apk/res/android"><application/></manifest>' > "$app/app/src/main/AndroidManifest.xml"
    printf 'package com.example.sample;\npublic class Hello {}\n' > "$app/app/src/main/java/com/example/sample/Hello.java"
    echo 'rootProject.name = "old"' > "$old/settings.gradle"
    (cd "$app" && gradle -q wrapper --gradle-version 9.9.4 && ./gradlew -q assembleDebug)
    (cd "$old" && gradle -q wrapper --gradle-version 8.14.3 && ./gradlew -q help)

    step "A running Gradle daemon makes the cleanup skip Gradle"
    age "$gradle_dir/caches/9.9.4" "$gradle_dir/wrapper/dists/gradle-9.9.4-bin"
    clean android --apply --yes --steps gradle
    says "$OUT" "Gradle skipped"
    there "$gradle_dir/caches/9.9.4"
    (cd "$app" && ./gradlew --stop >/dev/null); (cd "$old" && ./gradlew --stop >/dev/null)
    sleep 10

    step "List: nothing is deleted"
    age "$gradle_dir/caches/9.9.4" "$gradle_dir/wrapper/dists/gradle-9.9.4-bin" "$avd/Sample.avd" "$sdk/system-images"
    clean android --dry-run --steps gradle,system-images
    says "$OUT" "Gradle cache 9.9.4"
    says "$OUT" "gradle-9.9.4-bin"
    says "$OUT" "android-34/default/arm64-v8a"
    case "$OUT" in *android-35/default*) fail "the image the emulator uses is listed" ;; esac
    there "$gradle_dir/caches/9.9.4" "$sdk/system-images/android-34/default/arm64-v8a"

    step "Clean"
    clean android --apply --yes --steps gradle,system-images
    gone "$gradle_dir/caches/9.9.4" "$gradle_dir/wrapper/dists/gradle-9.9.4-bin" "$sdk/system-images/android-34/default/arm64-v8a"
    there "$gradle_dir/wrapper/dists/gradle-8.14.3-bin" "$gradle_dir/caches/8.14.3" "$gradle_dir/caches/modules-2" \
        "$sdk/system-images/android-35/default/arm64-v8a" "$avd/Sample.avd" "$app/app/src/main/java/com/example/sample/Hello.java"

    step "An unused emulator goes only when asked"
    age "$avd/Sample.avd"
    clean android --apply --yes --steps emulators
    gone "$avd/Sample.avd" "$avd/Sample.ini"

    step "The app still builds"
    (cd "$app" && ./gradlew -q clean assembleDebug && ./gradlew --stop >/dev/null)
    passed "Android app builds after the cleanup"
}

flutter_sample() {
    local app="$WORK/code/sample"
    step "Install Flutter and build a sample app with a plugin"
    git clone -q --depth 1 -b stable https://github.com/flutter/flutter.git "$RUNNER_TEMP/flutter"
    export PATH="$RUNNER_TEMP/flutter/bin:$PATH"
    flutter config --no-analytics >/dev/null
    mkdir -p "$WORK/code"
    (cd "$WORK/code" && flutter create sample >/dev/null)
    build_flutter() { (cd "$app" && flutter build apk --debug && flutter build ios --simulator); }
    (cd "$app" && flutter pub add path_provider)
    build_flutter
    (cd "$app" && git init -q && git add -A && git -c user.name=ci -c user.email=ci@example.invalid commit -qm sample)

    step "A project just built is left alone"
    clean flutter --projects "$WORK/code" --apply --yes
    there "$app/build" "$app/.dart_tool"

    step "Skipped while a flutter command runs"
    age "$app"
    (sleep 120 | flutter daemon >/dev/null 2>&1) &
    local daemon=$!
    sleep 30
    clean flutter --projects "$WORK/code" --apply --yes
    says "$OUT" "Flutter skipped"
    pkill -f 'flutter_tools.*daemon' || true
    kill "$daemon" 2>/dev/null || true
    sleep 5

    step "List, then clean"
    age "$app"
    clean flutter --projects "$WORK/code" --dry-run
    says "$OUT" "sample/build"
    says "$OUT" "sample/.dart_tool"
    there "$app/build"
    clean flutter --projects "$WORK/code" --apply --yes
    gone "$app/build" "$app/.dart_tool"
    there "$app/lib/main.dart" "$app/pubspec.lock"
    [ -z "$(git -C "$app" status --porcelain)" ] || { git -C "$app" status --short; fail "the cleanup changed tracked files"; }

    step "The app still builds"
    build_flutter
    passed "Flutter app builds after the cleanup"

    step "Pub cache, then build again"
    clean flutter --steps pub-cache --apply --yes
    gone "$HOME/.pub-cache/hosted"
    build_flutter
    passed "Flutter app builds after the pub cache was removed"
}

react_native_sample() {
    local app="$WORK/code/Sample"
    step "Create a React Native app and build both platforms"
    mkdir -p "$WORK/code"
    (cd "$WORK/code" && npx --yes @react-native-community/cli@latest init Sample --pm npm --install-pods false --skip-git-init)
    (cd "$app" && npm install --no-audit --no-fund && cd ios && pod install)
    build_android() { (cd "$app/android" && ./gradlew -q assembleDebug -PreactNativeArchitectures=arm64-v8a && ./gradlew --stop >/dev/null); }
    build_ios() {
        (cd "$app" && xcodebuild -quiet -workspace ios/Sample.xcworkspace -scheme Sample -configuration Debug \
            -destination 'generic/platform=iOS Simulator' -derivedDataPath ios/build ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build)
    }
    build_android
    build_ios
    (cd "$app" && git init -q && git add -A && git -c user.name=ci -c user.email=ci@example.invalid commit -qm sample)

    step "Skipped while Metro runs"
    (cd "$app" && exec npx react-native start > "$WORK/logs/metro.log" 2>&1) &
    local metro=$!
    for _ in $(seq 60); do curl -sf http://localhost:8081/status >/dev/null && break; sleep 2; done
    curl -sf -o /dev/null "http://localhost:8081/index.bundle?platform=ios&dev=true" || fail "Metro did not serve the app"
    age "$app"
    clean react-native --projects "$WORK/code" --apply --yes
    says "$OUT" "React Native skipped"
    pkill -f 'react-native(/cli\.js)? start' || true
    kill "$metro" 2>/dev/null || true
    sleep 5

    step "List, then clean build output and Metro caches"
    age "$app"
    local cache
    for cache in "${TMPDIR%/}"/metro-* "${TMPDIR%/}"/haste-map-*; do [ -d "$cache" ] && age "$cache"; done
    ls -d "${TMPDIR%/}"/*metro* "${TMPDIR%/}"/*haste* 2>/dev/null || echo "(no Metro caches in $TMPDIR)"
    clean react-native --projects "$WORK/code" --dry-run
    says "$OUT" "Sample/ios/build/Build"
    says "$OUT" "Sample/android/app/build"
    there "$app/ios/build/Build" "$app/ios/build/generated"
    clean react-native --projects "$WORK/code" --apply --yes
    gone "$app/ios/build/Build" "$app/android/app/build"
    there "$app/ios/build/generated" "$app/node_modules" "$app/ios/Pods" "$app/App.tsx" "$app/package-lock.json"
    [ -z "$(git -C "$app" status --porcelain)" ] || { git -C "$app" status --short; fail "the cleanup changed tracked files"; }

    step "Both platforms still build, without reinstalling anything"
    build_android
    passed "Android builds after the cleanup"
    build_ios
    passed "iOS builds after the cleanup"

    step "Dependencies and package caches, then install and build again"
    age "$app"
    clean react-native --projects "$WORK/code" --steps dependencies,package-caches --apply --yes
    gone "$app/node_modules" "$app/ios/Pods"
    (cd "$app" && npm ci --no-audit --no-fund && cd ios && pod install)
    build_android
    build_ios
    passed "Both build again after reinstalling"
}

case "${1:-}" in
    android) android_sample ;;
    flutter) flutter_sample ;;
    react-native) react_native_sample ;;
    *) echo "Usage: $0 android|flutter|react-native"; exit 1 ;;
esac
