# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
"""The script raspi-config with stand-ins for every command that could change this Mac. A copy of it runs: its PATH is one folder with the stand-ins and a few harmless
commands, its /etc is another folder, and its helper answers from a list. So it shows what raspi-config calls, and not what macOS then does."""
import concurrent.futures
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "raspi-config/raspi-config"
HARMLESS = "sed grep awk cut tr expr mktemp cat mv rm head tail paste printf id ps tput dirname basename mkdir chmod plutil cp cmp rmdir sleep sh true".split()
STANDS_IN = "launchctl sudo passwd diskutil pmset scutil systemsetup networksetup sysadminctl shutdown visudo install readlink ln defaults ipconfig route sync sysctl stat sw_vers rpi-eeprom-config rpi-eeprom-update".split()
PROGRAM = r'''#!@PYTHON@ -IS
import json, os, pathlib, subprocess, sys
file = pathlib.Path(os.environ["STAND_INS"]); state = json.loads(file.read_text()); name = os.path.basename(sys.argv[0]); words = sys.argv[1:]
def end(text="", status=0, error=""): file.write_text(json.dumps(state)); sys.stdout.write(text); sys.stderr.write(error); sys.exit(status)
if name == "helper" and words[0] == "whiptail":
    state["boxes"].append(words[1:])
    if "--msgbox" in words: end()
    answer = state["answers"].pop(0) if state["answers"] else 1
    end(error=answer) if isinstance(answer, str) else end(status=answer)
if name == "helper" and words[0] == "nonint" and len(words) == 2 and words[1] in state["knows"]:
    answer = state["knows"][words[1]]; end(answer + "\n") if isinstance(answer, str) else end(status=answer)
if name == "helper" and words[0] in state["lists"]: end(state["lists"][words[0]])
if name == "launchctl" and words[0] == "asuser": file.write_text(json.dumps(state)); sys.exit(subprocess.run(words[2:]).returncode)
if name == "sudo" and words[:1] == ["-H"]: file.write_text(json.dumps(state)); sys.exit(subprocess.run(words[3:]).returncode)
if name == "id" : end(("0" if words == ["-u"] else "501" if words[0] == "-u" else "root") + "\n")
state["calls"].append([name] + words)
if name == "rpi-eeprom-config" and words[:1] == ["--apply"]: state["applied"] = pathlib.Path(words[1]).read_text(); state["rights"] = pathlib.Path(words[1]).stat().st_mode & 0o777
if name == "join-wifi.sh": state["typed"] = open(words[0]).read()
if name == "install": state["installed"] = pathlib.Path(words[-2]).read_text()
if name in ("systemsetup", "readlink", "ln") and "zone" in state:
    # macOS's link: `spoils` says what becomes of it with each setting, one after the other: right, gone, or the old one
    if name == "readlink": end("/var/db/timezone/zoneinfo/" + state["zone"] + "\n") if state["zone"] else end("", 1)
    if name == "ln": state["zone"] = words[-2].split("/zoneinfo/")[1]; end()
    what = state["spoils"].pop(0) if state["spoils"] else "right"
    if what != "old": state["zone"] = words[-1] if what == "right" else ""
    end("### Error:-99\n")
said = state["says"].get(" ".join([name] + words), state["says"].get(name, ""))
end(said) if isinstance(said, str) else end(said[0], said[1])
'''


@unittest.skipUnless(sys.platform == "darwin" and os.environ.get("COMMANDS") and sys.version_info >= (3, 10), "slow, so Tools/build.sh test runs it on its own, with COMMANDS=1; the script is for macOS")
class RaspiConfigTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.place = pathlib.Path(folder.name)
        (self.place / "bin").mkdir()
        (self.place / "etc/sudoers.d").mkdir(parents=True)
        program = self.place / "program"
        program.write_text(PROGRAM.replace("@PYTHON@", sys.executable))
        program.chmod(0o755)
        for name in HARMLESS:
            found = next(place for place in ("/usr/bin", "/bin") if os.path.exists(f"{place}/{name}"))
            (self.place / "bin" / name).symlink_to(f"{found}/{name}")
        (self.place / "bin/id").unlink()
        for name in STANDS_IN + ["helper", "id", "join-wifi.sh"]:
            (self.place / "bin" / name).symlink_to(program)
        (self.place / "bin/start-partition.sh").write_text((SCRIPT.parents[1] / "rpi-eeprom/start-partition.sh").read_text())
        text = SCRIPT.read_text()
        for old, new in (("PATH=/usr/bin:/bin:/usr/sbin:/sbin\n", f"PATH={folder.name}/bin\n"), ("EEPROM_CONFIG=/usr/local/bin/", f"EEPROM_CONFIG={folder.name}/bin/"), ("EEPROM_UPDATE=/usr/local/bin/", f"EEPROM_UPDATE={folder.name}/bin/"), ("AUTOMATIC=/Library/Preferences/", f"AUTOMATIC={folder.name}/"), ("HELPER=/usr/local/libexec/PiUtilities/raspi-config-helper\n", f"HELPER={folder.name}/bin/helper\n"), ("JOIN_WIFI=/usr/local/libexec/PiUtilities/", f"JOIN_WIFI={folder.name}/bin/")):
            self.assertEqual(text.count(old), 1)
            text = text.replace(old, new)
        for name in ("sudoers.d", "default"):
            text = text.replace(f"/etc/{name}", f"{folder.name}/etc/{name}")
        self.script = self.place / "raspi-config"
        self.script.write_text(text)

    def go(self, *words, answers=(), knows=None, says=None, lists=None, person="pi.berry", **more):
        """One run with a state of its own, so that several can go at once: its exit status, its state, its output and its errors."""
        state = {"boxes": [], "calls": [], "answers": list(answers), "lists": lists or {}, "says": {"sysctl -n hw.memsize": "17179869184\n", **(says or {})},
                 "knows": {"is_pi": 0, "is_pifive": 0, "get_ssh": "1", "get_vnc": "1", "get_hostname": "raspberrypi", "get_boot_cli": "1", "get_autologin": "1", "get_autologin_desktop": "1",
                           "list_wlan_interfaces": "en0", "get_leds": 69, **(knows or {})}, **more}
        with tempfile.TemporaryDirectory() as own:
            file = pathlib.Path(own, "state.json")
            file.write_text(json.dumps(state))
            done = subprocess.run(["/bin/sh", str(self.script), *words], capture_output=True, text=True, stdin=subprocess.DEVNULL, env={**({"SUDO_USER": person} if person else {}), "TMPDIR": own, "TERM": "vt100", "STAND_INS": str(file)}, timeout=60)
            return done.returncode, json.loads(file.read_text()), done.stdout, done.stderr

    def run_it(self, *words, **more):
        status, self.state, self.output, self.error = self.go(*words, **more)
        self.calls = [" ".join(one) for one in self.state["calls"]]
        return status

    def nonint(self, *words, **more):
        return self.run_it("nonint", *words, **more)

    def test_services(self):
        absent = {"launchctl print system/com.openssh.sshd": ["", 113]}
        self.assertEqual(self.nonint("do_ssh", "0", says=absent), 1, "macOS does not have it afterwards")
        self.assertIn("launchctl enable system/com.openssh.sshd", self.calls)
        self.assertIn("launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist", self.calls)
        self.assertEqual(self.nonint("do_ssh", "0"), 0)
        self.assertEqual(self.nonint("do_ssh", "1"), 0)
        self.assertEqual(self.calls[0], "launchctl disable system/com.openssh.sshd")
        self.assertEqual(self.calls[-1], "launchctl bootout system/com.openssh.sshd")
        self.assertEqual((self.nonint("do_ssh", "2"), self.calls), (2, []), "as on Linux")
        self.assertEqual(self.nonint("do_vnc", "0"), 0)
        self.assertIn("launchctl enable system/com.apple.screensharing", self.calls)

    def test_names(self):
        self.assertEqual(self.nonint("do_hostname", "pi-5"), 0)
        self.assertEqual(self.calls, ["scutil --set LocalHostName pi-5", "scutil --set ComputerName pi-5", "scutil --set HostName pi-5"])
        for name in ("", "-pi", "pi-", "a b", "a.b", "pi;reboot", "x" * 64):
            self.assertEqual((self.nonint("do_hostname", name), self.calls), (1, []), name)

    def test_simple_settings(self):
        self.assertEqual((self.nonint("get_blanking", says={"pmset": " sleep 0\n displaysleep         30 (held)\n"}), self.output), (0, "0\n"))
        self.assertEqual((self.nonint("get_blanking", says={"pmset": " displaysleep         0\n"}), self.output), (0, "1\n"))
        self.assertEqual((self.nonint("do_blanking", "0", says={"pmset": " displaysleep 0\n"}), self.calls[-1]), (0, "pmset -a displaysleep 10"))
        self.assertEqual((self.nonint("do_blanking", "0", says={"pmset": " displaysleep 30\n"}), self.calls), (0, ["pmset -g"] * 2))
        self.assertEqual((self.nonint("do_blanking", "1"), self.calls), (0, ["pmset -g", "pmset -a displaysleep 0"]))
        self.assertEqual(self.nonint("do_change_timezone", "Europe/London", says={"readlink": "/var/db/timezone/zoneinfo/Europe/London\n"}), 0)
        self.assertIn("systemsetup -settimezone Europe/London", self.calls)
        self.assertEqual(self.nonint("do_change_timezone", "Europe/London", says={"readlink": "/var/db/timezone/zoneinfo/UTC\n"}), 1)
        self.assertEqual((self.nonint("do_change_timezone", "Mars/Base"), self.calls), (1, []))
        self.assertEqual((self.nonint("do_change_locale", "en_GB.UTF-8"), self.calls[-1]), (0, "helper set-locale en_GB.UTF-8"))
        self.assertEqual((self.nonint("do_configure_keyboard", "gb"), self.calls[-1]), (0, "helper set-keyboard gb"))
        self.assertEqual((self.nonint("do_audio", "1"), self.calls[-1]), (0, "helper set-audio-output 1"))
        self.assertEqual((self.nonint("do_expand_rootfs", says={"diskutil info /": "   Part of Whole:             disk3\n"}), self.calls[-1]), (0, "diskutil apfs resizeContainer disk3 0"))
        self.assertEqual(self.run_it("--expand-rootfs", says={"diskutil": ["", 1]}), 1)
        self.assertEqual((self.run_it("--memory-split"), self.output), (1, "Not currently supported\n"))

    def test_timezone(self):
        """Seen on a Pi: after some settings the link was missing. It is set again, and whatever happens there is one afterwards."""
        for spoils, status, zone, calls in (([], 0, "Asia/Tokyo", 1), (["gone"], 0, "Asia/Tokyo", 2), (["old", "gone"], 0, "Asia/Tokyo", 3), (["gone"] * 3, 1, "Europe/Paris", 4),
                                            (["old"] * 3, 1, "Europe/Paris", 3), (["gone"] * 6, 1, "Europe/Paris", 6)):
            with self.subTest(spoils):
                self.assertEqual(self.nonint("do_change_timezone", "Asia/Tokyo", zone="Europe/Paris", spoils=list(spoils)), status, self.error)
                self.assertEqual((self.state["zone"], len([one for one in self.calls if one.startswith("systemsetup")])), (zone, calls))
                self.assertEqual("It is Europe/Paris" in self.error, status == 1)
        self.assertEqual((self.nonint("do_change_timezone", "Asia/Tokyo", zone="", spoils=["gone"] * 3), self.state["zone"]), (1, ""), "there was none before")
        self.assertIn("not set", self.error)
        # macOS sets it by the place: off, but only if the chosen one is in force.
        automatic = self.place / "com.apple.timezone.auto"
        (self.place / "com.apple.timezone.auto.plist").write_text("")
        for active, spoils, written in (("1", [], True), ("0", [], False), ("1", ["old"] * 3, False)):
            self.nonint("do_change_timezone", "Asia/Tokyo", zone="Europe/Paris", spoils=list(spoils), says={f"defaults read {automatic} Active": active + "\n"})
            self.assertEqual(f"defaults write {automatic} Active -bool false" in self.calls, written, (active, spoils))
        refused = {f"defaults read {automatic} Active": "1\n", f"defaults write {automatic} Active -bool false": ["", 1]}
        self.assertEqual((self.nonint("do_change_timezone", "Asia/Tokyo", zone="Europe/Paris", spoils=[], says=refused), self.state["zone"]), (1, "Asia/Tokyo"))
        self.assertIn("goes on setting it by the place", self.error)
        self.nonint("do_change_timezone", "Asia/Tokyo", zone="", spoils=["gone"] * 3)
        self.assertIn("not set", self.error)

    def test_wifi(self):
        for name, password in (("My $Net * ", "p'a \"s s"), ("Net", "-"), ("-n", "back\\slash %s"), ("Net", "0123456789abcdef" * 4), ("Open", "")):
            self.assertEqual(self.nonint("do_wifi_ssid_passphrase", name, *([password] if password else [])), 0)
            self.assertEqual((self.state["calls"], self.state["typed"]), ([["join-wifi.sh", "/dev/stdin", "en0"]], f"{name}\n{password}\n"), "neither is an argument, as everybody could see that")
        for code, line in ((3, "kept, not joined now: the network was not found"), (4, "not joined, and what macOS knew is unchanged: the network refused, so the password may be wrong"), (5, "joined, but"), (1, "NOT kept")):
            self.assertEqual(self.nonint("do_wifi_ssid_passphrase", "Net", "secret123", says={"join-wifi.sh": [f"join-wifi: {line}\n", code]}), 1)
            self.assertTrue(self.error.endswith(f"raspi-config: {line}\n"), self.error)
            self.assertNotIn("secret123", self.output + self.error)
        self.assertEqual((self.nonint("do_wifi_ssid_passphrase", "a\nb", "secret123"), self.calls), (1, []))
        # An installation that isn't whole, or has the wrong rights, is named: seen on a Pi.
        script = self.place / "bin/join-wifi.sh"
        target = script.readlink()
        script.unlink()
        script.write_text("#!/bin/sh\n")
        for gone in (False, True):
            if gone: script.unlink()
            self.assertEqual((self.nonint("do_wifi_ssid_passphrase", "Net", "secret123"), self.calls), (1, []))
            self.assertIn("join-wifi.sh is missing or can't be started", self.error)
        script.symlink_to(target)
        # In the menu: whoever is on Wi-Fi now is told before that it can cut them off, and can still turn back.
        joins, failed, now = ["join-wifi.sh", "/dev/stdin", "en0"], {"join-wifi.sh": ["join-wifi: not joined\n", 4]}, {"ipconfig getifaddr en0": "192.0.2.7\n"}
        for answers, says, asked, joined, told in (([0, 1], now, True, True, False), ([1, 1], now, True, False, False), ([1], {}, False, True, False), ([0, 0, 1], {**now, **failed}, True, True, True)):
            with self.subTest(answers=answers):
                self.run_it(answers=["1 x", "S1 Wireless LAN", "Net", "secret123", *answers], says=says)
                texts = ["|".join(one) for one in self.state["boxes"]]
                self.assertEqual((any("up to three minutes" in one for one in texts), joins in self.state["calls"], any("not joined" in one for one in texts)), (asked, joined, told))
                self.assertNotIn("secret123", "".join(texts) + self.output + self.error)
        self.assertEqual((self.nonint("do_wifi_ssid_passphrase", "x", knows={"list_wlan_interfaces": ""}), self.calls), (1, []))

    def test_automatic_login(self):
        self.assertEqual((self.nonint("do_autologin", "2"), self.calls), (1, ["sysadminctl -autologin set -userName pi.berry -password -"]), "still off afterwards")
        self.assertEqual((self.nonint("do_autologin", "0"), self.calls), (0, []))
        self.assertEqual((self.nonint("do_autologin", "3", knows={"get_autologin_desktop": "0"}), self.calls), (0, []))
        self.assertEqual((self.nonint("do_boot_behaviour", "B3", knows={"get_autologin_desktop": "0"}), self.calls), (1, ["helper nonint do_boot_target B2", "sysadminctl -autologin off"]))
        self.assertEqual((self.nonint("do_boot_behaviour", "B1"), self.calls), (0, ["helper nonint do_boot_behaviour B1"]))
        self.assertEqual(self.nonint("do_boot_target", "B9", says={"helper nonint do_boot_target B9": ["", 1]}), 1)

    def test_text_console(self):
        """What it costs is asked before anything is changed, and not said twice."""
        price, change = "It costs something", "helper nonint do_boot_target B1 Console"
        said = {change: f"raspi-config: {price}\nraspi-config: the way back\n"}
        for answers, knows, asked, changed in (([0, 1], {}, True, True), ([1, 1], {}, True, False), ([1], {"get_boot_cli": "0"}, False, True), ([1], {"about_text_console": 69}, False, False)):
            with self.subTest(answers=answers, knows=knows):
                self.run_it(answers=["1 x", "S5 Boot", "B1 Console", *answers], says=said, knows={"about_text_console": price, **knows})
                texts = ["|".join(one) for one in self.state["boxes"]]
                self.assertEqual((any(one.startswith("--yesno") and price in one and "--defaultno" in one for one in texts), change in self.calls), (asked, changed))
                shown = [one for one in texts if one.startswith("--msgbox") and "the way back" in one]
                self.assertEqual((len(shown), any(price in one for one in shown)), (1 if changed else 0, changed and not asked))
        self.run_it(answers=["1 x", "S5 Boot", "B2 Desktop", 1], knows={"get_boot_cli": "0"})
        self.assertFalse(any(one[0] == "--yesno" and "text console" in "".join(one) for one in self.state["boxes"]), "the way back costs nothing")
        self.assertIn("helper nonint do_boot_target B2 Desktop", self.calls)

    def test_admin_password(self):
        self.assertEqual(self.nonint("do_sudo_pass", "1"), 0)
        self.assertEqual(self.state["installed"], "pi.berry ALL=(ALL) NOPASSWD: ALL\n")
        self.assertTrue(self.calls[-1].endswith("/etc/sudoers.d/010_pi_berry-nopasswd") and "-m 0440" in self.calls[-1])
        code, state, _, _ = self.go("nonint", "do_sudo_pass", "1", says={"visudo": ["", 1]})
        self.assertEqual((code, "installed" in state), (1, False), "sudo would not read it any more")
        file = self.place / "etc/sudoers.d/010_pi_berry-nopasswd"
        file.write_text("x")
        self.assertEqual((self.nonint("do_sudo_pass", "0"), file.exists()), (0, False))

    def test_proxies(self):
        services = {"networksetup -listnetworkserviceorder": "An asterisk (*) denotes that a network service is disabled.\n(*) Old\n(Hardware Port: Old, Device: en9)\n\n(1) USB 10/100\n(Hardware Port: USB 10/100, Device: en5)\n\n"
                    "(2) Wi-Fi\n(Hardware Port: Wi-Fi, Device: en0)\n", "route -n get default": "   route to: default\n  interface: en0\n"}
        self.assertEqual(self.nonint("do_proxy", "all", "http://proxy.lan:3128/", says=services), 0)
        self.assertEqual(self.state["calls"][-2:], [["networksetup", "-setwebproxy", "Wi-Fi", "proxy.lan", "3128"], ["networksetup", "-setsecurewebproxy", "Wi-Fi", "proxy.lan", "3128"]])
        self.assertEqual((self.nonint("do_proxy", "http", "", says=services), self.calls[-1]), (0, "networksetup -setwebproxystate Wi-Fi off"))
        self.assertEqual(self.nonint("do_proxy", "no", "localhost,*.lan", says={**services, "route -n get default": ""}), 0)
        self.assertEqual(self.state["calls"][-1], ["networksetup", "-setproxybypassdomains", "USB 10/100", "localhost", "*.lan"])
        self.assertEqual(self.nonint("do_proxy", "http", "http://me:secret@proxy", says=services), 69)
        self.assertNotIn("secret", self.output + self.error + " ".join(self.calls))
        self.assertEqual(self.nonint("get_proxy", "http", says={**services, "networksetup -getwebproxy Wi-Fi": "Enabled: Yes\nServer: p\nPort: 80\n"}), 0)
        self.assertEqual(self.output, "http://p:80\n")
        self.assertEqual((self.nonint("get_proxy", "https", says={**services, "networksetup -getsecurewebproxy Wi-Fi": "Enabled: No\nServer: p\nPort: 80\n"}), self.output), (0, "\n"))

    def test_bootloader(self):
        settings = "[all]\nBOOT_UART=1\nBOOT_ORDER=0xf614\nNET_INSTALL_AT_POWER_ON=1\nSD_BOOT_MAX_RETRIES=2\n"
        says = {"rpi-eeprom-config": settings, "rpi-eeprom-update -L": "/images/pieeprom-2026-12-02.bin\n"}
        for words, applied in ((["do_boot_order", "B1"], "[all]\nBOOT_UART=1\nBOOT_ORDER=0xf461\nNET_INSTALL_AT_POWER_ON=1\n"), (["do_boot_order", "B2"], "[all]\nBOOT_UART=1\nBOOT_ORDER=0xf146\nNET_INSTALL_AT_POWER_ON=1\n"),
                               (["do_network_install_ui", "B2"], settings.replace("NET_INSTALL_AT_POWER_ON=1\n", "")), (["do_power_off_on_halt", "B1"], settings + "POWER_OFF_ON_HALT=1\nWAKE_ON_GPIO=0\n")):
            with self.subTest(words):
                self.assertEqual((self.nonint(*words, says=says), self.state["applied"]), (0, applied))
                self.assertTrue(self.calls[-1].endswith(" /images/pieeprom-2026-12-02.bin"))
                self.assertEqual(self.state["rights"], 0o600, "some of the settings are for root alone")
        self.assertEqual(self.nonint("do_boot_order", "B1", says={**says, "rpi-eeprom-config": ["", 1]}), 1, "nothing is written without the old settings")
        self.assertNotIn("applied", self.state)
        self.assertEqual(self.nonint("do_boot_order", "B9", says=says), 1)
        # What waits for the restart already is the base, and not what the bootloader still has.
        waiting = settings.replace("0xf614", "0xf416")
        self.assertEqual(self.nonint("do_power_off_on_halt", "B1", says={**says, "rpi-eeprom-update -P": waiting}), 0)
        self.assertEqual(self.state["applied"], waiting + "POWER_OFF_ON_HALT=1\nWAKE_ON_GPIO=0\n")
        for part in ("[gpio8=0]\nX=1\n", "[config.txt]\nuart_2ndstage=1\n"):
            self.assertEqual(self.nonint("do_boot_order", "B1", says={**says, "rpi-eeprom-config": settings + part}), 1)
            self.assertIn("rpi-eeprom-config --edit", self.error)
            self.assertNotIn("applied", self.state)
        # No image of this version: a script gets an error, and a person is asked.
        gone = {**says, "rpi-eeprom-update -L": ["", 4], "rpi-eeprom-update -l": "/images/pieeprom-new.bin\n"}
        self.assertEqual(self.nonint("do_boot_order", "B1", says=gone), 1)
        self.assertNotIn("applied", self.state)
        for answer, applies in ((1, False), (0, True)):
            self.run_it(answers=["6 x", "A4 Boot Order", "B1 SD Card Boot ", answer, 1], says=gone)
            self.assertEqual("applied" in self.state, applies)
            self.assertTrue([box for box in self.state["boxes"] if "Install pieeprom-new.bin anyway?" in " ".join(box)])

    def test_what_is_not_here(self):
        self.assertEqual((self.nonint("do_wayland", "W2"), self.output), (69, ""))
        self.assertIn("raspi-config: ", self.error)
        self.assertEqual(self.nonint("no_such_word"), 127)
        self.assertEqual((self.nonint("do_i2c", "0"), self.nonint("do_i2c", "1")), (0, 69))
        self.assertEqual((self.run_it("batch", "get_ssh", "get_pi_type"), self.output), (0, "get_ssh 1\nget_pi_type 5\n"))

    def test_config_txt_without_a_start_partition(self):
        """Nothing here says where the Pi started from. test_rpi_eeprom.py has the change itself."""
        self.assertEqual((self.nonint("do_usb_current", "0"), self.output), (1, ""))
        self.assertIn("Nothing was changed", self.error)
        self.assertEqual(self.nonint("do_usb_current", "7"), 7)
        self.assertEqual(self.nonint("set_config_var", "arm_freq", "3000"), 69)

    def test_room_for_more(self):
        limits = '{"CurrentSize": 1000000000, "MaximumSize": %d}'
        for most, answer in ((1000000000, "1\n"), (9000000000, "0\n")):
            says = {"diskutil info /": "   Part of Whole:  disk3\n", "diskutil apfs resizeContainer disk3 limits -plist": limits % most}
            self.assertEqual((self.nonint("get_can_expand", says=says), self.output), (0, answer))
        self.assertEqual((self.nonint("get_can_expand", says={"diskutil": ["", 1]}), self.output), (0, "1\n"))

    def test_about(self):
        for version in ("1.2.3\n7\n", None):
            if version:
                (self.place / "bin/version").write_text(version)
            else:
                (self.place / "bin/version").unlink()
            self.run_it(answers=["9 About raspi-config", 1])
            box = next(" ".join(one) for one in self.state["boxes"] if "straightforward way" in " ".join(one))
            self.assertIn("Version: 1.2.3" if version else "Version: not known", box)
            self.assertNotIn("7", box.split("Version:")[1].split(" 20 70")[0])

    def test_for_the_whole_mac(self):
        """As on Linux: for the system, and for whoever is logged in. Before the first account a daemon of root's calls it."""
        for word, value, name in (("do_configure_keyboard", "gb", "keyboard"), ("do_change_locale", "en_GB.UTF-8", "locale")):
            self.assertEqual((self.nonint(word, value), self.calls), (0, [f"helper set-system-{name} {value}", f"helper set-{name} {value}"]))
            for nobody in ("root", "_mbsetupuser", "loginwindow", ""):
                with self.subTest(nobody):
                    says = {"stat": nobody + "\n"}
                    self.assertEqual(self.nonint(word, value, person=None, says=says), 0, self.error)
                    self.assertEqual([one for one in self.calls if one.startswith("helper")], [f"helper set-system-{name} {value}"])
            self.assertEqual(self.nonint(word, "xx", says={f"helper set-system-{name} xx": ["", 1]}), 1)
            self.assertEqual(len(self.calls), 1, "nothing for the person either")
        for words in (["do_audio", "0"], ["do_browser", "safari"], ["do_change_pass"]):
            self.assertEqual(self.nonint(*words, person=None, says={"stat": "root\n"}), 69)
            self.assertIn("Nobody is logged in", self.error)

    def test_settings_that_can_not_be_written(self):
        """The disk is full just there, or nothing can be moved: then no line is lost without a word, and no file with the settings stays."""
        text = SCRIPT.read_text()
        function = text[text.index("\nchange_lines() {"):]
        function = function[:function.index("\n}\n") + 3]
        for breaks, wanted in (("", (0, "[all]\nB=2\nA=9\n")), ("printf() { return 1; }", (1, None)), ("mv() { return 1; }", (1, None)), ("grep() { return 2; }", (1, None)), ("mktemp() { return 1; }", (1, None))):
            with self.subTest(breaks), tempfile.TemporaryDirectory() as own:
                settings = pathlib.Path(own, "settings")
                settings.write_text("[all]\nA=1\nB=2\n")
                done = subprocess.run(["/bin/sh", "-c", f'mktemp() {{ /usr/bin/mktemp "{own}/tmp.XXXXXX"; }}\n{breaks}\n{function}\nchange_lines "$1" "^A" "A=9"', "sh", str(settings)], capture_output=True, text=True, timeout=20)
                self.assertEqual((done.returncode, settings.read_text() if settings.exists() else None), wanted)
                self.assertEqual(os.listdir(own), ["settings"] if wanted[1] else [])

    def test_every_item_of_the_menu(self):
        """Each one opens, does nothing when it is left, and brings the menu back."""
        lists = {name: "a\tA thing\nb c\tAnother one\n" for name in ("keyboards", "locales", "timezones", "browsers", "audio-outputs")}
        menus, runs = {"1": 10, "2": 4, "3": 7, "4": 2, "5": 4, "6": 14}, []
        for menu, count in menus.items():
            self.run_it(answers=[f"{menu} x", 1, 1])
            offered = [one for one in self.state["boxes"] if "--menu" in one][1]
            items = [one for one in offered[offered.index("--menu") + 5:] if one[:1].isupper() and one[1:2].isdigit()]
            self.assertEqual(len(items), count, items)
            runs += [(menu, item) for item in items]
        self.assertEqual(len(runs), 41)
        with concurrent.futures.ThreadPoolExecutor(6) as pool:
            done = pool.map(lambda one: self.go(answers=[f"{one[0]} x", one[1], 255, 255, 255, 255], lists=lists), runs)
            for (_, item), (code, state, _, error) in zip(runs, done):
                with self.subTest(item):
                    self.assertEqual((code, error), (1, ""), "the escape key ends the first menu, as on Linux")
                    texts, calls = [" ".join(box) for box in state["boxes"]], [" ".join(one) for one in state["calls"]]
                    self.assertFalse([one for one in texts if "Programmer error" in one], texts)
                    # Their script takes the escape key at a question for an error.
                    if [one for one in texts if "error running" in one]:
                        self.assertTrue([one for one in texts if one.startswith("--yesno")], texts)
                    self.assertGreaterEqual(len(texts), 4)
                    self.assertFalse([one for one in calls if one.startswith(("scutil", "sysadminctl", "shutdown", "networksetup -set", "rpi-eeprom-config --apply", "install", "launchctl", "pmset -a", "helper set"))], calls)

    def test_choosing_and_restarting(self):
        self.run_it(answers=["5 x", "L2 Timezone", "Europe/London", 1, 1], lists={"timezones": "Europe/London\t \nEurope/Paris\t \n"}, says={"readlink": "/zoneinfo/Europe/London"})
        self.assertIn("systemsetup -settimezone Europe/London", self.calls)
        menu = next(box for box in self.state["boxes"] if "Select the time zone" in box)
        self.assertEqual(menu[-4:], ["Europe/London", " ", "Europe/Paris", " "])
        self.run_it(answers=["6 x", "A4 Boot Order", "B2 NVMe/USB Boot", 1, 0], says={"rpi-eeprom-config": "BOOT_ORDER=0xf1\n", "rpi-eeprom-update -L": "/i.bin\n"})
        self.assertEqual((self.state["applied"], self.calls[-1]), ("BOOT_ORDER=0xf146\n", "shutdown -r now"))
        self.run_it(answers=["1 x", "S4 Hostname", "bad name", 1])
        self.assertTrue([box for box in self.state["boxes"] if "There was an error running option S4 Hostname" in " ".join(box)])


if __name__ == "__main__":
    unittest.main()
