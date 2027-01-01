#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# boot-mode's logic with a launchctl, an nvram, an id and a gettytab made up here. Changes nothing of this Mac
set -u; cd "$(dirname "$0")"; W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; mkdir "$W/bin"; bad=0
cat > "$W/bin/launchctl" <<'X'
#!/bin/bash
L="$W/list"; s="${2#system/}"
case "$1" in
  print-disabled) [ -z "${BLIND:-}" ] || exit 1; echo "disabled services = {"; sed 's/^\(.*\) \(.*\)$/	"\1" => \2/' "$L"; echo "}";;
  enable|disable) [ "${BREAK:-}" = "$1 $s" ] && exit 1; grep -v "^$s " "$L" > "$L.n"; echo "$s ${1}d" >> "$L.n"; mv "$L.n" "$L";;
  print) exit 113;;
  bootstrap) grep -q "^$(basename "$3" .plist) disabled" "$L" && exit 5; echo "$2 $3" >> "$W/started";;
esac
X
printf '#!/bin/sh\ncase "$2" in "") echo "${FAKE_ID:-0}";; tester) echo 555;; root) echo 0;; *) exit 1;; esac\n' > "$W/bin/id"; printf '#!/bin/sh\n[ -n "${WINDOW:-}" ]\n' > "$W/bin/pgrep"; cat > "$W/bin/sysctl" <<'X'
#!/bin/bash
# kern.consmute is there only with MUTE=1; what is written to it lands in the file mute
case "$*" in "-n kern.bootargs") echo "${ARGS:-}";; "-n kern.consmute") [ -n "${MUTE:-}" ];; "-n kern.text_start") [ -z "${OLDKERNEL:-}" ] && echo "${MARK:-0}";; kern.consmute=*) [ -n "${MUTE:-}" ] && echo "${1#*=}" > "$W/mute";; *) exit 1;; esac
X
cat > "$W/bin/nvram" <<'X'
#!/bin/bash
# The settings are the file word, and what is on the drive the file saved. FAIL=1: nothing can be set, FAIL=save: not saved
case "$*" in
  pitaya-text) [ -e "$W/oldword" ] && printf 'pitaya-text\t1\n' || { echo "nvram: Error getting variable" >&2; exit 1; };; "-d pitaya-text") [ -z "${STUCK:-}" ] || exit 1; rm -f "$W/oldword";;
  pitaya-text-47719F50) [ -e "$W/word" ] && printf 'pitaya-text-47719F50\t%s\n' "$(cat "$W/word")" || { echo "nvram: Error getting variable" >&2; exit 1; };;
  pitaya-text-47719F50=1) [ "${FAIL:-}" != 1 ] || exit 1; echo 1 > "$W/word"; echo set >> "$W/calls"; { grep -c disabled "$W/list"; grep -c "getty enabled" "$W/list"; grep -c "iM=" "$W/gettytab"; } | tr "\n" " " > "$W/before";;   # what stood already when the word was set
  "-d pitaya-text-47719F50") [ "${FAIL:-}" != 1 ] || exit 1; rm -f "$W/word"; echo gone >> "$W/calls";;
  -s) [ "${FAIL:-}" != save ] || exit 1; rm -f "$W/saved"; [ ! -e "$W/word" ] || cp "$W/word" "$W/saved";;
  *) exit 9;;
esac
X
cat > "$W/bin/ioreg" <<'X'
#!/bin/bash
case "$*" in
  "-r -c IOHIKeyboard -d 1") [ ! -e "$W/plugged" ] || echo "+-o IOHIDKeyboard";;
  "-r -c BroadcomBCM2712Display -d 1 -k Text Console Supported") [ -z "${HANDS:-}" ] || printf '+-o BroadcomBCM2712Display\n    {\n      "Text Console Supported" = %s\n    }\n' "$HANDS";;
  "-w 0 -r -c BroadcomBCM2712FirmwareScreen -d 1") case "${MON:-none}" in none) ;; start) printf "+-o screen\n    {\n      \"Why the Firmware's Picture\" = \"no monitor was at either port at the start\"\n    }\n";; *) n=0; echo "+-o screen"; for m in $MON; do printf '      "Monitor at HDMI %s" = %s\n' $n "$m"; n=1; done;; esac;;
  "-r -c IOMobileFramebuffer -d 1") [ -n "${NODISPLAY:-}" ] || echo "+-o BroadcomBCM2712Display";;
  "-p IODeviceTree -rn chosen -d 1 -k apfs-preboot-uuid") [ -n "${NOGROUP:-}" ] || printf '+-o chosen\n    {\n      "apfs-preboot-uuid" = <"47719F50-5527-44A3-9F59-8170528D8C14">\n    }\n';;
  "-p IODeviceTree -rn chosen -d 1 -k pitaya-text") [ -z "${KNOWS:-}" ] || printf '+-o chosen\n    {\n      "pitaya-text" = <%s>\n    }\n' "$KNOWS";;
esac
X
printf '#!/bin/sh\nexec /bin/sleep 0.05\n' > "$W/bin/sleep"
printf '#!/bin/sh\n[ ! -e "$W/vaults" ] || { sed 1d "$W/vaults" > "$W/v"; r=$(head -1 "$W/vaults"); mv "$W/v" "$W/vaults"; [ -z "$r" ] || exit "$r"; }\nexit "${VAULT:-1}"\n' > "$W/bin/fdesetup"   # FileVault: 0 on, 1 off, else no answer
printf '#!/bin/sh\n' > "$W/bin/sync"; chmod +x "$W"/bin/*
sed -e "s|^PATH=.*|PATH=$W/bin:/usr/bin:/bin:/usr/sbin:/sbin; W=$W; export PATH W|" -e "s|TAB=/etc/gettytab|TAB=$W/gettytab|" -e "s|JOB=/Library/LaunchDaemons|JOB=$W|" -e "s|RUN=/var/run/boot-mode.word|RUN=$W/run-word|" -e "s|LOOKED=/var/run/boot-mode.looked|LOOKED=$W/looked|" -e "s|SCREEN=/var/run/boot-mode.screen|SCREEN=$W/screen|" -e "s|CON=/dev/console|CON=$W/con|" -e 's/^safe() {.*/safe() { [ -z "${UNSAFE:-}" ] \&\& [ -f "$1" ]; }; real_safe() {/' boot-mode > "$W/boot-mode"; chmod +x "$W/boot-mode"
# what the display driver answers, one line for each question: a status, or "slow" and then 0
cat > "$W/raspi-config-helper" <<'X'
#!/bin/bash
echo "$*" >> "$W/asked"; r=$(head -1 "$W/screens" 2> /dev/null); sed 1d "$W/screens" > "$W/s.n" 2> /dev/null && mv "$W/s.n" "$W/screens"
[ "$r" != slow ] || { /bin/sleep 4; r=0; }; exit "${r:-0}"
X
chmod 755 "$W/raspi-config-helper"; export W
B="$W/boot-mode"; fresh() { : > "$W/list"; rm -f "$W"/*.plist; cp /etc/gettytab "$W/gettytab"; }
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "BAD  $1: '$2', not '$3'"; bad=1; fi; }
first() { "$B" status 2> /dev/null | sed -n "1s/^next: //p"; }; code() { "$@" > /dev/null 2>&1; echo $?; }
export KNOWS=02000000   # what the loader says in the device tree: it can do all of it
fresh; is "as Apple ships it" "$(first)" desktop
is "console" "$(code "$B" console)" 0; is "status after it" "$(first)" console; is "one word in gettytab" "$(diff /etc/gettytab "$W/gettytab" | grep -c '^>')" 1
is "in the entry default" "$(sed -n '/^default:/,/[^\\]$/p' "$W/gettytab" | grep -c 'iM=.*/boot-mode prompt:im=')" 1
cp "$W/gettytab" "$W/once"; is "console twice" "$(code "$B" console)" 0; is "changes nothing more" "$(code cmp "$W/once" "$W/gettytab")" 0
echo '# a line of the owner' >> "$W/gettytab"; is "desktop" "$(code "$B" desktop)" 0; is "status after it" "$(first)" desktop
is "gettytab as before, with the owner's line" "$( (cat /etc/gettytab; echo '# a line of the owner') | cmp - "$W/gettytab" && echo same)" same
is "desktop twice" "$(code "$B" desktop)" 0
fresh; sed -i '' 's|:im=|:iM=/my/own:im=|' "$W/gettytab"; cp "$W/gettytab" "$W/own"; "$B" console > /dev/null; is "an iM of the owner stays" "$(code cmp "$W/own" "$W/gettytab")" 0
fresh; echo "com.apple.getty enabled" > "$W/list"; is "half set" "$(first)" mixed; is "and says so" "$(code "$B" status)" 3
fresh; is "a failure" "$(BREAK='disable com.apple.loginwindow' code "$B" console)" 1; is "is put back" "$(first)" desktop; is "gettytab too" "$(code cmp /etc/gettytab "$W/gettytab")" 0
fresh; is "not root" "$(FAKE_ID=501 code "$B" console)" 4; is "changed nothing" "$(cat "$W/list")" ""; is "status needs no root" "$(FAKE_ID=501 code "$B" status)" 0
is "list not readable" "$(BLIND=1 first)" unknown; is "and says so" "$(BLIND=1 code "$B" status)" 1
fresh; echo "com.apple.loginwindow disabled" > "$W/list"; "$B" desktop > /dev/null; is "desktop mends a half-set one" "$(first)" desktop
line() { ARGS="$2" "$B" status | sed -n "s/^$1: //p"; }; keys() { line keyboard "$1"; }; next() { line keyboard-next ""; }; word() { cat "$W/$1" 2> /dev/null || echo none; }; Y=02000000; K=hid-legacy-shim=1
is "keyboard, no argument" "$(keys "-v cpus=4")" off; is "with it" "$(keys "-v hid-legacy-shim=1 cpus=4")" on; is "with it as the last" "$(keys "hid-legacy-shim=1")" on; is "with it as 0" "$(keys "-v hid-legacy-shim=0")" off
# the keyboard's word: KNOWS is what the loader says in the device tree
fresh; is "keyboard-next, a loader that doesn't know it" "$(KNOWS= next)" off; is "a kernel that doesn't" "$(OLDKERNEL=1 KNOWS=$Y next)" off; is "one that does, asked at the desktop" "$(KNOWS=$Y next)" on; is "other values" "$(KNOWS=00000000 next; KNOWS=01000000 next; KNOWS=00000002 next; KNOWS=02 next)" "off
off
off
off"
# refused, and nothing changed: launchd's list, gettytab, the word
no() { rm -f "$W/calls"; fresh; "$@" > "$W/said" 2>&1; echo "$? $(grep -c 'Nothing was changed' "$W/said") $(cat "$W/list")$(word calls) $(code cmp /etc/gettytab "$W/gettytab") $(first)"; }; N="1 1 none 0 desktop"
is "console without a loader" "$(KNOWS= no "$B" console)" "$N"; is "with an older one, which gives the keyboard alone" "$(KNOWS=01000000 no "$B" console)" "$N"; is "without a kernel that knows the mark" "$(OLDKERNEL=1 no "$B" console)" "$N"
is "a loader that names no volume group" "$(NOGROUP=1 no "$B" console)" "$N"; is "with FileVault" "$(VAULT=0 no "$B" console)" "$N"; is "FileVault does not answer" "$(VAULT=2 no "$B" console)" "$N"; is "desktop is never refused" "$(KNOWS= OLDKERNEL=1 VAULT=0 code "$B" desktop; word calls)" "0
none"
is "console says what it costs, before it changes anything" "$(BREAK='enable com.apple.getty' "$B" console 2> /dev/null | grep -cE 'System Integrity Protection off|network addresses'; "$B" 2>&1 | grep -c 'Protection off, not every effect'; "$B" console | sed -n '$s/,.*//p')" "2
1
console"; is "the word comes last" "$(cat "$W/before")" "3 1 1 "; "$B" desktop > /dev/null; rm -f "$W/calls"
is "console with it" "$(KNOWS=$Y code "$B" console; word saved; KNOWS=$Y next)" "0
1
on"; is "desktop" "$(KNOWS=$Y code "$B" desktop; word word; word saved; ls "$W" | grep -c run-word$)" "0
none
none
0"
KNOWS=$Y "$B" console > /dev/null; is "desktop takes it away with a loader that doesn't know it, too" "$(KNOWS= code "$B" desktop; word word; word saved)" "0
none
none"
rm -f "$W/calls"; is "desktop again sets nothing" "$(KNOWS=$Y code "$B" desktop; word calls)" "0
none"
for f in 1 save; do is "the word cannot be kept ($f): console is put back" "$(FAIL=$f KNOWS=$Y code "$B" console; first; ls "$W" | grep -c run-word$)" "1
desktop
0"; KNOWS=$Y "$B" desktop > /dev/null; done
KNOWS=$Y "$B" console > /dev/null; mv "$W/bin/launchctl" "$W/bin/launchctl.own"; printf '#!/bin/bash\n[ "$1 $2" != "disable system/com.apple.getty" ] || echo 1 > "$W/word"\nexec "$W/bin/launchctl.own" "$@"\n' > "$W/bin/launchctl"; chmod +x "$W/bin/launchctl"
is "the prompt sets it while desktop works: taken away again" "$(KNOWS=$Y code "$B" desktop; word word; word saved; first)" "0
none
none
desktop"; mv "$W/bin/launchctl.own" "$W/bin/launchctl"
touch "$W/oldword"; is "a word for an older loader goes too" "$(code "$B" desktop; ls "$W" | grep -c oldword)" "0
0"; touch "$W/oldword"; is "it cannot be taken away: named" "$(STUCK=1 "$B" desktop 2>&1 | grep -c 'nvram -d pitaya-text; sudo nvram -s')" 1; rm "$W/oldword"
# putting back fails: never without a word, as with the loader's word alone each key would come twice
fresh; used0() { rm -f "$W/word" "$W/saved" "$W/calls"; }; used0; mv "$W/bin/nvram" "$W/bin/nvram.own"; printf '#!/bin/bash\ncase "$*" in "-d pitaya-text-47719F50") exit 1;; -s) exit 1;; esac\nexec "$W/bin/nvram.own" "$@"\n' > "$W/bin/nvram"; chmod +x "$W/bin/nvram"
is "console fails and the word stays: told, with the way out" "$("$B" console 2>&1 | grep -c 'nvram -d pitaya-text-47719F50; sudo nvram -s'; code "$B" console; word word)" "1
1
1"; mv "$W/bin/nvram.own" "$W/bin/nvram"; used0
fresh; mv "$W/bin/launchctl" "$W/bin/launchctl.own"; printf '#!/bin/bash\ncase "$1 $2" in "disable system/com.apple.logind" | "enable system/com.apple.loginwindow") exit 1;; esac\nexec "$W/bin/launchctl.own" "$@"\n' > "$W/bin/launchctl"; chmod +x "$W/bin/launchctl"
is "console fails and launchd's list cannot be put back: told" "$("$B" console 2>&1 | grep -c 'only a part was put back'; code "$B" console; word word)" "1
1
none"; mv "$W/bin/launchctl.own" "$W/bin/launchctl"; "$B" desktop > /dev/null
"$B" console > /dev/null; is "desktop cannot save: it says so each time, and never that it is done" "$(FAIL=save code "$B" desktop; FAIL=save code "$B" desktop; word saved; FAIL=save "$B" desktop 2>&1 | grep -c 'sudo nvram -s')" "1
1
1
1"; is "and the next one that can save does it" "$(code "$B" desktop; word saved; first)" "0
none
desktop"; is "a loader that never reads it: no reason to fail" "$(KNOWS= FAIL=save code "$B" desktop)" 0
KNOWS=$Y "$B" console > /dev/null; is "it cannot be taken away: desktop changes nothing" "$(FAIL=1 KNOWS=$Y code "$B" desktop; first; FAIL=1 KNOWS=$Y "$B" desktop 2>&1 | grep -c 'sudo nvram -d pitaya-text-47719F50; ')" "1
console
1"
export KNOWS=$Y; # The prompt works on in the background: on a busy Mac it may still do so when the next check begins, and leave a file of its own there
idle() { for i in $(seq 200); do /usr/bin/pgrep -f "$W/boot-mode prompt" > /dev/null || return; sleep 0.1; done; echo "BAD  the prompt's job does not end"; bad=1; }
used() { idle; rm -f "$W/word" "$W/saved" "$W/calls" "$W/con"; }   # as the loader does it at the start
rm -f "$W/run-word"; used; is "after a text start" "$(keys "$K"; next)" "on
off"; ARGS=$K "$B" prompt > /dev/null; w() { for i in $(seq 100); do [ -e "$W/$1" ] && break; sleep 0.1; done; sleep 0.2; }; told() { for i in $(seq 100); do grep -q "$1" "$W/con" 2> /dev/null && { echo 1; return; }; sleep 0.1; done; echo 0; }; w run-word; is "the prompt sets it again" "$(word saved; next; word con)" "1
on
none"
used; ARGS=$K "$B" prompt > /dev/null; idle; is "once in each start" "$(word calls)" none; again() { used; rm -f "$W/run-word" "$W/run-word.told"; ARGS=$K "$B" prompt > /dev/null; }
FAIL=save again; is "it cannot be saved at the prompt: told" "$(told 'desktop comes: macOS could not save')" 1; rm -f "$W/con"; FAIL=save ARGS=$K "$B" prompt > /dev/null; idle; is "once in each start" "$(word con)" none
VAULT=0 again; is "FileVault switched on since: told, no word" "$(told 'desktop comes: FileVault is on'; word calls)" "1
none"; printf '2\n2\n' > "$W/vaults"; again; w run-word; is "FileVault answers late, early in a start: the word is set" "$(word saved; word con)" "1
none"; rm -f "$W/vaults"; VAULT=2 again; is "it never answers: no word" "$(told 'does not say whether FileVault is off'; word calls)" "1
none"
# an ordinary start, with System Integrity Protection on: launchd has taken the three out of its list, and the desktop is there with the text login behind it
sed -i '' '/ disabled$/d' "$W/list"; is "after an ordinary start: half set" "$(first)" mixed; rm -f "$W/before"; again; w run-word; is "the power went before the prompt had set the word: it writes all of it behind the desktop" "$(first; word saved; word con; cat "$W/before")" "console
1
none
3 1 1 "
off3() { sed -i '' -e '/WindowServer/d' -e '/loginwindow/d' -e '/logind/d' "$W/list"; }
off3; VAULT=0 again; is "not with FileVault" "$(told 'FileVault is on'; first; word calls)" "1
mixed
none"; OLDKERNEL=1 again; is "not with a kernel that doesn't know the mark" "$(told 'or the kernel'; first; word calls)" "1
mixed
none"
cp "$W/gettytab" "$W/keep"; cp /etc/gettytab "$W/gettytab"; again; idle; is "a text login of somebody's own, on a serial port: left alone" "$(first; word calls; word con)" "mixed
none
none"; cp "$W/keep" "$W/gettytab"
mv "$W/bin/launchctl" "$W/bin/launchctl.own"; printf '#!/bin/bash\n[ "$1 $2" != "disable system/com.apple.logind" ] || cp /etc/gettytab "$W/gettytab"\nexec "$W/bin/launchctl.own" "$@"\n' > "$W/bin/launchctl"; chmod +x "$W/bin/launchctl"
again; idle; is "desktop comes in between: all of it goes out again" "$(grep -c disabled "$W/list"; word word; word saved; ls "$W" | grep -c run-word$)" "0
none
none
0"; mv "$W/bin/launchctl.own" "$W/bin/launchctl"; cp "$W/keep" "$W/gettytab"
"$B" console > /dev/null; mv "$W/bin/launchctl" "$W/bin/launchctl.own"; printf '#!/bin/bash\n[ "$1" = print-disabled ] || grep -c "iM=" "$W/gettytab" >> "$W/order"\nexec "$W/bin/launchctl.own" "$@"\n' > "$W/bin/launchctl"; chmod +x "$W/bin/launchctl"; rm -f "$W/order"; "$B" desktop > /dev/null
is "desktop: the word in gettytab goes first" "$(sort -u "$W/order")" 0; mv "$W/bin/launchctl.own" "$W/bin/launchctl"
is "console writes all of it again" "$(code "$B" console; first; cat "$W/before")" "0
console
3 1 1 "
H=hid-legacy-shim=1; one() { idle; rm -f "$W/con" "$W/looked"; ARGS=$1 "$B" prompt > /dev/null; w looked; grep -c 'No keyboard found' "$W/con" 2> /dev/null || [ -e "$W/con" ] || echo none; }
is "no keyboard connected: told, also with the argument by hand" "$(one $H)" 1; rm "$W/con"; ARGS=$H "$B" prompt > /dev/null; idle; is "once in each start" "$(ls "$W" | grep -c '^con$')" 0; touch "$W/plugged"; is "one connected: nothing said" "$(one $H)" none
rm "$W/plugged" "$W/looked"; ARGS= "$B" prompt > /dev/null; idle; is "without Apple's path: nothing said" "$(ls "$W" | grep -cE '^(con|looked)$')" 0; touch "$W/plugged"
# /var/run can be written to by more than root: a link there is never followed
echo safe > "$W/victim"; for l in run-word looked run-word.told; do rm -f "$W/$l"; done; ln -s "$W/victim" "$W/looked"; rm "$W/looked"; ln -s "$W/victim2" "$W/run-word"; ln -s "$W/victim2" "$W/looked"; used; ARGS=$K "$B" prompt > /dev/null; for i in $(seq 40); do [ -L "$W/run-word" ] || break; sleep 0.1; done; sleep 0.5; is "links in /var/run are not followed" "$(ls "$W" | grep -c victim2; [ -L "$W/run-word" ] || [ -L "$W/looked" ] || echo files)" "0
files"
"$B" desktop > /dev/null; rm -f "$W/run-word"; used; ARGS=$K "$B" prompt > /dev/null; idle; is "a prompt in desktop mode sets none" "$(word calls)" none
"$B" console > /dev/null; KNOWS= again; is "a loader that can no longer do it: told" "$(told 'desktop comes: the loader or the kernel')" 1; rm -f "$W/con"; KNOWS= ARGS=$K "$B" prompt > /dev/null; idle; is "once in each start" "$(word con; word calls)" "none
none"; OLDKERNEL=1 again; is "the kernel likewise" "$(told 'desktop comes: the loader or the kernel'; word calls)" "1
none"; touch "$W/boot-mode.keys.plist"; "$B" console > /dev/null; is "the old helper's job goes" "$(ls "$W" | grep -c plist)" 0; "$B" desktop > /dev/null
fresh; sed -i '' 's|:im=|:iM=/opt/x/old/boot-mode prompt:im=|' "$W/gettytab"; is "another copy in gettytab is told" "$("$B" status | grep -c 'by another copy')" 1; "$B" console > /dev/null
is "and goes out" "$(grep -c '/opt/x/old' "$W/gettytab")" 0; is "for this one" "$(grep -c "iM=$(cd "$W" && pwd -P)/boot-mode prompt:im=" "$W/gettytab")" 1; "$B" desktop > /dev/null; is "and desktop leaves nothing" "$(code cmp /etc/gettytab "$W/gettytab")" 0
fresh; is "a file others can change" "$(UNSAFE=1 code "$B" console)" 1; is "changes nothing" "$(cat "$W/list"; code cmp /etc/gettytab "$W/gettytab")" 0
# the real safe() with files of this Mac, only looked at
sed -n '/^safe() {/,/^}/p' boot-mode > "$W/safe.sh"; try() { sh -c '. "$1"; if safe "$2"; then echo yes; else echo no; fi' - "$W/safe.sh" "$1"; }
ln -s /usr/libexec/getty "$W/link"; cp /usr/bin/true "$W/mine"
is "safe: a file of the system" "$(try /usr/libexec/getty)" yes; is "a file in a folder of a user" "$(try "$(cd "$W" && pwd -P)/mine")" no; is "a link" "$(try "$W/link")" no; is "a folder everybody can write to" "$(try "$(cd /tmp && pwd -P)/$(ls /tmp | head -1)")" no
is "desktop-now is gone" "$(code "$B" desktop-now)" 2
T() { grep -o ':iM=.*im=' "$W/gettytab" | sed "s|$(cd "$W" && pwd -P)|P|"; }; S() { MUTE=${2-1} "$B" status | sed -n "s/^$1: //p"; }
fresh; is "autologin" "$(code "$B" console --autologin tester)" 0; is "its words" "$(T)" ":iM=P/boot-mode prompt:al=tester:im="; is "status names it" "$(S autologin)" tester; is "and messages off" "$(S messages)" off; is "messages on without the kernel's switch" "$(S messages "")" on
is "with messages" "$(code "$B" console --messages --autologin tester)" 0; is "its words" "$(T)" ":iM=P/boot-mode prompt --messages:al=tester:im="; is "status: messages on" "$(S messages)" on; is "autologin still told" "$(S autologin)" tester; cp "$W/gettytab" "$W/once"
is "the same again" "$(code "$B" console --autologin tester --messages; cmp "$W/once" "$W/gettytab" && echo same)" "0
same"; is "console alone takes both away" "$("$B" console > /dev/null; T)" ":iM=P/boot-mode prompt:im="; "$B" console --autologin tester > /dev/null; "$B" desktop > /dev/null; is "desktop too" "$(code cmp /etc/gettytab "$W/gettytab")" 0
is "nobody of that name" "$(code "$B" console --autologin nobodyhere)" 1; is "not root" "$(code "$B" console --autologin root)" 1; is "no name" "$(code "$B" console --autologin)" 2; is "a name with a colon" "$(code "$B" console --autologin 'a:lo=/x')" 2; is "nothing changed by those" "$(first; code cmp /etc/gettytab "$W/gettytab")" "desktop
0"; is "a word status does not know" "$(code "$B" status --messages)" 2
fresh; sed -i '' '/^default:/,/[^\\]$/s|:im=|:al=own:im=|' "$W/gettytab"; cp "$W/gettytab" "$W/own"; is "an al of the owner: no second one" "$(code "$B" console --autologin tester)" 1; is "all put back" "$(first; code cmp "$W/own" "$W/gettytab")" "desktop
0"; "$B" console > /dev/null; is "without autologin our prompt goes in" "$(T)" ":iM=P/boot-mode prompt:im="; "$B" desktop > /dev/null; is "and out" "$(code cmp "$W/own" "$W/gettytab")" 0
fresh; m() { cat "$W/mute"; }; MUTE=1 "$B" prompt > /dev/null; is "the prompt silences" "$(m)" 1; MUTE=1 "$B" prompt --messages > /dev/null; is "not with --messages" "$(m)" 0; MUTE=1 "$B" prompt > /dev/null; MUTE=1 "$B" desktop > /dev/null; is "desktop lets them come" "$(m)" 0
"$B" console > /dev/null; is "prompt without the kernel's switch" "$(code "$B" prompt)" 0; fresh; rm -f "$W/started"
fresh; is "screen, with a loader that sees to it" "$(ARGS="serial=3" "$B" status | sed -n 's/^screen: //p')" on
for l in "|on" "serial=3|off" "serial=0 vcmirror=0|on" "vcmirror=0|on" "-v serial=3 vcmirror=0 x=*|off" "-v serial=3 vcmirror=1 x=*|on" "serial=0x13|off" "serial=3 vcmirror=1 vcmirror=0|off" "serial=3 serial=0x10|on" "serial=3 vcmirror=0 vcmirror=1|on" "serial=2|on" "serial=09z|on" "xserial=3|on"; do
    is "screen with '${l%|*}'" "$(KNOWS= ARGS="${l%|*}" "$B" status | sed -n 's/^screen: //p')" "${l#*|}"; done
# the screen after FileVault's page: ask <answers of the driver>, then the prompt as getty calls it; what it drew, how often the driver was asked
"$B" desktop > /dev/null; fresh; "$B" console > /dev/null; ask() { used; rm -f "$W"/run-word* "$W"/screen* "$W/asked"; printf '%s\n' "$@" > "$W/screens"; }; asked() { grep -c show-text-console "$W/asked" 2> /dev/null || [ -e "$W/asked" ] || echo none; }; C=$(printf '\033[H\033[2J')
drew() { s=$SECONDS; [ "$(ARGS=$K "$B" prompt $(sed -n "s/.*iM=[^ ]*boot-mode prompt\([^:]*\):.*/\1/p" "$W/gettytab"))" = "$C" ] && echo "drawn $((SECONDS - s < 4 ? 1 : 0))"; }
ask 0; is "an ordinary start: the driver is not asked" "$(HANDS=Yes drew; idle; asked)" "drawn 1
none"; ask 0; is "a driver that cannot give it back: neither" "$(MARK=1 drew; idle; asked; HANDS=No MARK=1 drew; idle; asked)" "drawn 1
none
drawn 1
none"; export MARK=1 HANDS=Yes
ask 0; is "a text start: asked once, and the login is drawn" "$(drew; idle; asked; word con)" "drawn 1
1
none"; ask 75 75 0; is "the window system is still there: asked again" "$(drew; idle; asked; word con)" "drawn 1
3
none"; ask 69; is "it cannot: the login all the same, and no second question" "$(drew; idle; asked; word con)" "drawn 1
1
none"; ask slow; is "a slow answer: the login does not wait, and comes once more" "$(drew; idle; asked; grep -c 'Press Return' "$W/con")" "drawn 1
1
1"; ask $(yes 75 | head -40); is "never: it ends, and the login was drawn" "$(drew; idle; asked; word con)" "drawn 1
31
none"; is "nothing is left in /var/run" "$(ls "$W" | grep -c '^screen\.')" 0
ask 0; is "a helper that others can change: not run" "$(UNSAFE=1 drew; idle; asked)" "drawn 1
none"
# with FileVault
is "FileVault, and the driver can: told" "$(line filevault ""; HANDS= line filevault "")" "on
off"; "$B" desktop > /dev/null; export VAULT=0; is "console with it" "$(code "$B" console; first)" "0
console"; is "and says that it is experimental, only with FileVault" "$("$B" console | grep -c 'experimental.*restart.*desktop$'; VAULT=1 "$B" console | grep -c experimental)" "1
0"; "$B" desktop > /dev/null; is "without such a driver: refused" "$(HANDS= no "$B" console)" "$N"; is "FileVault does not answer: refused" "$(VAULT=2 no "$B" console)" "$N"; fresh; "$B" console > /dev/null
ask 0; is "the screen has come: the next start is text, too" "$(drew; idle; word saved; word con)" "drawn 1
1
none"; ask 69; is "it has not: the desktop comes, and it is said" "$(drew; idle; word word; grep -c 'has not given the screen back' "$W/con")" "drawn 1
none
1"; off3; ask 0; is "after an ordinary start it is prepared again" "$(MARK=0 drew; idle; asked; word saved; first)" "drawn 1
none
1
console"; off3; ask 0; is "but not without such a driver" "$(HANDS= MARK=0 drew; idle; word word; first)" "drawn 1
none
mixed"
# FileVault and no monitor: the serial port is the console
export HANDS=; for l in "No No|serial=3|on" "No No|serial=0x13|on" "start|serial=3|on" "No No|serial=1|off" "No No|serial=2|off" "No No||off" "No No|serial=3 serial=0|off" "No Yes|serial=3|off" "Yes No|serial=3|off" "No|serial=3|off" "|serial=3|off" "Maybe No|serial=3|off"; do
    IFS='|' read -r m a w <<< "$l"; is "monitors '$m', '$a'" "$(MON=$m line filevault "$a")" "$w"; done
is "no display at all" "$(NODISPLAY=1 line filevault serial=3; NODISPLAY=1 line filevault ""; NODISPLAY=1 NOGROUP=1 line filevault serial=3)" "on
off
off"
"$B" desktop > /dev/null; fresh; export MON="No No"; is "console with it, by the serial port" "$(ARGS=serial=3 code "$B" console; first)" "0
console"; "$B" desktop > /dev/null; is "not on the serial port: refused" "$(ARGS= no "$B" console)" "$N"; is "with a monitor: refused, as ever" "$(MON="No Yes" ARGS=serial=3 no "$B" console)" "$N"; fresh; ARGS=serial=3 "$B" console > /dev/null
WAS=$K; K="$K serial=3"; ask 0; is "its next start is text, too, and no driver is asked" "$(drew; idle; asked; word saved; word con)" "drawn 1
none
1
none"; ask 0; is "a monitor has come that stays with the page: the desktop, and it is said" "$(MON="No Yes" drew; idle; word word; grep -c 'FileVault is on' "$W/con")" "drawn 1
none
1"; K=$WAS; unset MON; export HANDS=Yes; "$B" desktop > /dev/null; fresh; "$B" console > /dev/null; unset VAULT
rm -f "$W/asked"; is "console runs the helper once before, without asking for the screen" "$(code "$B" console; cat "$W/asked"; rm -f "$W/asked"; HANDS= code "$B" console; word asked)" "0
nonint is_pi
0
none"
# for one start
"$B" desktop > /dev/null; fresh; is "once" "$("$B" console --once | grep -c 'for the next start only'; T; line once ""; word saved; first)" "1
:iM=P/boot-mode prompt --once:im=
on
1
console"; is "a prompt in this very start leaves it" "$(MARK=0 drew; idle; word saved; first)" "drawn 1
1
console"; ask 0; is "in that start: said, and nothing prepared" "$(ARGS=$K "$B" prompt --once | od -An -c | tr -d ' \n' | grep -c 'J.*Thisstartwiththetextloginwaschosenforonce.*comes.\\r\\n$'; idle; word word; word con)" "1
none
none"; is "at each prompt of it" "$(ARGS=$K "$B" prompt --once | grep -c 'chosen for once'; ARGS=$K "$B" prompt | grep -c 'chosen for once')" "1
0"; off3; ask 0; is "the start after it: all of it goes out" "$(MARK=0 drew; idle; first; word word; code cmp /etc/gettytab "$W/gettytab")" "drawn 1
desktop
none
0"; is "with the other words" "$("$B" console --autologin tester --messages --once > /dev/null; T; line once ""; S messages; S autologin)" ":iM=P/boot-mode prompt --messages --once:al=tester:im=
on
on
tester"; is "console without it: for good" "$("$B" console > /dev/null; T; line once "")" ":iM=P/boot-mode prompt:im=
off"; unset MARK HANDS; "$B" desktop > /dev/null; fresh
is "wrong word" "$(code "$B" windows)" 2; is "no word" "$(code "$B")" 2
[ $bad = 0 ] && echo "ALL OK" || { echo "NOT OK"; exit 1; }
