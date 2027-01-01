#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
# Deletes pitayaOS Settings, and takes back what macOS knows from it: the picture of this computer and the widgets. In the Trash that would not be so: macOS
# knows an app there, too, and goes on showing its picture until the Trash is emptied.
#
#   Tools/remove_pi_settings.sh [path of the app]          by default /Applications/pitayaOS Settings.app
#   Tools/remove_pi_settings.sh "/Applications/Pi Settings.app"          the same app under its former name; what was chosen in it stays for the new one
#
# An app that belongs to root, as an installer puts it there, needs sudo in front of this. It says so before it changes anything.
#
# If the app opens at login, turn that off in it first: whether macOS forgets it by itself has not been tried.
# It touches nothing else: no other copy of the app, no file of the system, and not what was chosen in the app (defaults delete io.xcr.PiSettings).
set -euo pipefail
app="${1:-/Applications/pitayaOS Settings.app}"
fail() { echo "$1" >&2; exit 1; }
[ -d "$app" ] && [ ! -L "$app" ] || fail "There is no app at $app."
app="$(cd "$app" && pwd -P)"
[ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist" 2>/dev/null)" = io.xcr.PiSettings ] || fail "$app isn't pitayaOS Settings. Nothing was changed."
# First whether it can be deleted: each folder in it, and the one around it.
if [ "$(id -u)" -ne 0 ]; then
    locked="$(find "$app" -type d -exec sh -c 'for one; do [ -w "$one" ] || { echo "$one"; exit; }; done' sh {} +)"
    [ -w "$(dirname "$app")" ] && [ -z "$locked" ] || fail "$app can only be deleted with sudo. Nothing was changed. Type: sudo \"$0\" \"$app\""
fi
# With sudo it is still the person's own list of widgets and apps that has to forget it.
as_person() {
    if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
        launchctl asuser "$(id -u "$SUDO_USER")" sudo -u "$SUDO_USER" "$@"
    else
        "$@"
    fi
}
# Only this copy. The driver gives the fan its own curve back by itself.
program="$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$app/Contents/Info.plist")"
running() { ps -axo pid=,comm= | awk -v path="$app/Contents/MacOS/$program" '{ pid = $1; sub(/^ *[0-9]+ /, ""); if ($0 == path) print pid }'; }
for pid in $(running); do kill "$pid"; done
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -z "$(running)" ] && break; sleep 0.3; done
[ -z "$(running)" ] || fail "$program doesn't quit. Nothing was removed."
widgets="$app/Contents/PlugIns/PiSettingsWidgets.appex"
as_person pluginkit -r "$widgets" 2>/dev/null || true
rm -r "$app" || fail "$app couldn't be deleted."
# After it is gone, or macOS finds it again. That it isn't there any more is no mistake.
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
as_person "$lsregister" -u "$app" >/dev/null 2>&1 || true
echo "$program is deleted. A picture that macOS has kept can stay until the next login."
