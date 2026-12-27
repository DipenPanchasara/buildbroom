#!/bin/bash

# Installs BuildBroom: the buildbroom command, the schedule and the menu bar app.
#
#   ./install.sh               install, with questions
#   ./install.sh --no-app      command line only, no menu bar app
#   ./install.sh --uninstall   remove everything
#
# Other options are passed on to "buildbroom setup" (for example --yes or --frequency daily).

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_PATH="${BB_APP_PATH:-$HOME/Applications/BuildBroom.app}"
BUILD_APP=true
PASS=()

for arg in "$@"; do
    case "$arg" in
        --no-app) BUILD_APP=false ;;
        --uninstall) exec bash "$ROOT/libexec/setup.sh" --uninstall ;;
        -h|--help) awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "$0"; exit 0 ;;
        *) PASS+=("$arg") ;;
    esac
done

[ "$(uname)" = "Darwin" ] || { echo "❌ BuildBroom runs on macOS only."; exit 1; }

build_app() {
    local bin="$ROOT/app/.build/release/BuildBroom" version build
    version="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ROOT/bin/buildbroom")"
    # The commit the app was built from; "+" marks uncommitted changes. Empty outside a git copy.
    build="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null)"
    [ -n "$build" ] && [ -n "$(git -C "$ROOT" status --porcelain 2>/dev/null)" ] && build="$build+"
    echo "🔨 Building the menu bar app (the first build takes a minute)…"
    ( cd "$ROOT/app" && swift build -c release 2>&1 | tail -3 ) || return 1
    [ -x "$bin" ] || return 1
    rm -rf "$APP_PATH"
    mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
    cp "$ROOT/app/Resources/AppIcon.icns" "$APP_PATH/Contents/Resources/AppIcon.icns"
    cp "$bin" "$APP_PATH/Contents/MacOS/BuildBroom"
    cat > "$APP_PATH/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.buildbroom.menubar</string>
    <key>CFBundleName</key><string>BuildBroom</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleExecutable</key><string>BuildBroom</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${version:-0.0.0}</string>
    <key>CFBundleVersion</key><string>${build:-unknown}</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>BuildBroomNotifications</key><true/>
</dict>
</plist>
EOF
    codesign --force --sign - "$APP_PATH" >/dev/null 2>&1 || true
    echo "✅ Menu bar app: $APP_PATH"
}

if [ "$BUILD_APP" = true ]; then
    if ! command -v swift >/dev/null 2>&1 || ! xcode-select -p >/dev/null 2>&1; then
        echo "The menu bar app needs Swift, which comes with Apple's command line tools."
        if [ -t 0 ]; then
            read -r -p "Install the command line tools now? [Y/n] " answer
            case "${answer:-y}" in
                [Nn]*) ;;
                *) xcode-select --install >/dev/null 2>&1
                   echo "Finish the installation in the window that opened, then run ./install.sh again."
                   exit 0 ;;
            esac
        fi
        echo "⚠️  Continuing without the menu bar app. Run ./install.sh again later to add it."
        BUILD_APP=false
    fi
fi

if [ "$BUILD_APP" = true ]; then
    build_app || { echo "⚠️  The menu bar app could not be built. Continuing with the command line only."; rm -rf "$APP_PATH"; }
fi

# setup copies the command, writes the schedule and starts the menu bar app at login.
bash "$ROOT/libexec/setup.sh" ${PASS[@]+"${PASS[@]}"} || exit $?

[ -d "$APP_PATH" ] && open "$APP_PATH"
exit 0
