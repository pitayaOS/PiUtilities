#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
# Deletes Pi Settings, and takes back what macOS knows from it: the picture of this computer and the widgets. In the Trash that would not be so: macOS
# knows an app there, too, and goes on showing its picture until the Trash is emptied.
#
#   Tools/remove_pi_settings.sh [path of the app]          by default /Applications/Pi Settings.app
#
# If the app opens at login, turn that off in it first: whether macOS forgets it by itself has not been tried.
# It touches nothing else: no other copy of the app, no file of the system, and not what was chosen in the app (defaults delete io.xcr.PiSettings).
set -euo pipefail
app="${1:-/Applications/Pi Settings.app}"
fail() { echo "$1" >&2; exit 1; }
[ -d "$app" ] && [ ! -L "$app" ] || fail "There is no app at $app."
app="$(cd "$app" && pwd -P)"
[ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist" 2>/dev/null)" = io.xcr.PiSettings ] || fail "$app isn't Pi Settings. Nothing was changed."
# Only this copy. The driver gives the fan its own curve back by itself.
running() { ps -axo pid=,comm= | awk -v path="$app/Contents/MacOS/Pi Settings" '{ pid = $1; sub(/^ *[0-9]+ /, ""); if ($0 == path) print pid }'; }
for pid in $(running); do kill "$pid"; done
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -z "$(running)" ] && break; sleep 0.3; done
[ -z "$(running)" ] || fail "Pi Settings doesn't quit. Nothing was removed."
widgets="$app/Contents/PlugIns/PiSettingsWidgets.appex"
pluginkit -r "$widgets" 2>/dev/null || true
rm -r "$app" || fail "$app couldn't be deleted."
# After it is gone, or macOS finds it again. That it isn't there any more is no mistake.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" >/dev/null 2>&1 || true
echo "Pi Settings is deleted. A picture that macOS has kept can stay until the next login."
