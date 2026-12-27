#!/bin/bash

# Shows one notification: bash notify.sh "title" "message"
# It is sent by the menu bar app, with its icon. Without the app, or when macOS does not
# allow the app to notify, it is sent as a script notification (shown as Script Editor).
# Prints which way was used: app or script.

APP="${BB_APP_PATH:-$HOME/Applications/BuildBroom.app}"

# An app built before it could notify would just start a second menu bar icon, so ask the bundle first.
if grep BuildBroomNotifications "$APP/Contents/Info.plist" >/dev/null 2>&1 &&
    "$APP/Contents/MacOS/BuildBroom" --notify "$1" "$2" >/dev/null 2>&1; then
    echo app
    exit 0
fi

t="${1//\\/\\\\}"; t="${t//\"/\\\"}"
m="${2//\\/\\\\}"; m="${m//\"/\\\"}"
osascript -e "display notification \"$m\" with title \"$t\"" >/dev/null 2>&1 || exit 1
echo script
