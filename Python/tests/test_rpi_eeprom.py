# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
"""rpi-eeprom-config and rpi-eeprom-update as they lie in rpi-eeprom/, with Raspberry Pi's own images and a folder in place of the partition that a Pi starts from. A copy of
the scripts runs, with stand-ins for whatever would touch a drive or the network. Whether a Pi's bootloader takes the files only a Pi can show."""
import hashlib
import json
import os
import pathlib
import plistlib
import re
import subprocess
import sys
import tempfile
import time
import unittest

HERE = pathlib.Path(__file__).resolve().parents[2]
THEIRS = HERE / "external/rpi-eeprom"
HELPER = pathlib.Path(os.environ.get("PIHEADER_LIBRARY", HERE / "build/DerivedData/Build/Products/Debug/libPiHeader.dylib")).with_name("raspi-config-helper")
IMAGES = {day: THEIRS / f"firmware-2712/default/pieeprom-{day}.bin" for day in ("2026-11-16", "2026-11-29", "2026-12-02")}
NOW = 1796195647                    # the build time of 2026-12-02
SETTINGS = "[all]\nBOOT_UART=1\nBOOT_ORDER=0xf461\nNET_INSTALL_AT_POWER_ON=1\n"      # those of the simulated board
HARMLESS = "sed grep awk cut tr cat cmp dirname head tail printf df date sort find wc shasum plutil mkdir rmdir chmod sh sync".split()
PROGRAM = r'''#!@PYTHON@ -IS
import json, os, pathlib, shutil, subprocess, sys
place = pathlib.Path("@PLACE@"); state = json.loads((place / "state.json").read_text()); name = os.path.basename(sys.argv[0]); words = sys.argv[1:]
with open(place / "calls.txt", "a") as log: log.write(" ".join([name] + words) + "\n")
def end(text="", status=0): sys.stdout.write(text); sys.exit(status)
def plist(value): import plistlib; return plistlib.dumps(value).decode()
def unmount():
    file = place / "mounted"; target = pathlib.Path(file.read_text()); target.unlink(); target.mkdir(); file.unlink()
    # What macOS had in its memory was right, and what the drive has is not.
    spoilt = place / "firmware" / state["damage"]
    if state["damage"] and spoilt.is_file() and not spoilt.is_symlink(): data = bytearray(spoilt.read_bytes()); data[len(data) // 2] ^= 1; spoilt.write_bytes(data)
    end()
if name == "id": end(state["uid"] + "\n")
if name == "sysctl": end(state["boot"] + "\n")
if name == "stat": end((state["owner"] if words[-1].endswith("/etc/rpi-eeprom-update") else state["folders"].get(os.path.basename(words[-1]), "0 755")) + "\n")
if name == "helper":
    if words[:2] == ["nonint", "get_pi_type"]: end("5\n")
    if words[0] == "whiptail":
        # Whoever sits at the menu: each time the next answer, a word or a status
        boxes = place / "boxes.txt"; boxes.write_text((boxes.read_text() if boxes.exists() else "") + " ".join(words[1:]).replace("\n", " ") + "\n")
        if "--msgbox" in words: end()
        given = place / "given.txt"; count = len(given.read_text()) if given.exists() else 0; given.write_text("x" * (count + 1))
        answer = state["answers"][count]; sys.stderr.write(answer if isinstance(answer, str) else ""); sys.exit(0 if isinstance(answer, str) else answer)
    if words[0] == "boot-mode": end(state["mode"] + "\n")
    if words[0] == "bootloader-time": end(state["now"] + "\n") if state["now"] else end("", 1)
    if words[0] == "min-boot-ver": end(state["min"] + "\n")
    os.execve("@HELPER@", ["helper"] + words, {**os.environ, "RASPI_CONFIG_SIMULATE": "1", "RASPI_CONFIG_SIMULATED_UPDATE": str(place / "bin/rpi-eeprom-update")})
if name == "diskutil":
    mounted, words = place / "mounted", [one for one in words if one != "quiet"]
    if words[:2] == ["info", "-plist"] and words[2] in ("disk0s2", "disk0s4"): end(plist({"MountPoint": mounted.read_text() if mounted.exists() and (place / "which").read_text() == words[2] else ""}))
    if words[0] == "info": end((place / (words[2].strip("/") or "root")).with_suffix(".plist").read_text())
    if words[0] == "list": end((place / ("physical.plist" if words[-1] == "physical" else "list.plist")).read_text())
    if words[0] == "unmount" and mounted.exists() and not state["busy"]: unmount()
    if words[0] == "mount" and words[-1] in ("disk0s2", "disk0s4") and not mounted.exists():
        count = place / "mounts.txt"; count.write_text(count.read_text() + "x" if count.exists() else "x")
        if state["mounts"] and len(count.read_text()) > state["mounts"]: end("", 1)
        target = pathlib.Path(words[words.index("-mountPoint") + 1]) if "-mountPoint" in words else place / "Volumes"
        if target.is_dir(): target.rmdir()
        target.symlink_to(place / ("firmware" if words[-1] == "disk0s2" else "another")); mounted.write_text(str(target)); (place / "which").write_text(words[-1]); end()
    end("", 1)
if name == "umount": unmount()
if name in ("cp", "mv", "rm") and any(str(place / "firmware") in os.path.realpath(one) for one in words if one.startswith("/")):
    # The power goes at one of these steps: it is done by half, and nothing after it reaches the drive.
    steps = place / "steps.txt"; count = len(steps.read_text()) + 1 if steps.exists() else 1; steps.write_text("x" * count)
    if state["cut"] and count >= state["cut"]:
        if name == "cp" and count == state["cut"]: data = pathlib.Path(words[-2]).read_bytes(); pathlib.Path(words[-1]).write_bytes(data[:len(data) // 2])
        end("", 1)
if name == "cp": shutil.copyfile(words[-2], words[-1]); end()
if name == "rm": [pathlib.Path(one).unlink(missing_ok=True) for one in words if not one.startswith("-")]; end()
if name == "mv":
    # A rename that has taken the old file away before it failed
    if state["breaks"] and words[-1].endswith("/" + state["breaks"]): pathlib.Path(words[-1]).unlink(missing_ok=True); end("", 1)
    os.replace(words[-2], words[-1]); end()
if name == "install": shutil.copyfile(words[-2], words[-1]); end()
if name == "curl":
    if not state["net"]: end("", 6)
    url, out = words[-1], words[words.index("-o") + 1]
    if "api.github" in url: pathlib.Path(out).write_text(json.dumps(state["net"]))
    else:
        data = bytearray(pathlib.Path("@IMAGES@", url.split("/")[-1]).read_bytes())
        if state["spoil"]: data[700000] ^= 1
        pathlib.Path(out).write_bytes(data)
    end()
'''


@unittest.skipUnless(sys.platform == "darwin" and os.environ.get("COMMANDS") and sys.version_info >= (3, 10) and HELPER.exists() and IMAGES["2026-12-02"].exists(), "needs macOS, the built helper and Raspberry Pi's repository beside this one; slow, so Tools/build.sh test runs it on its own, with COMMANDS=1")
class EEPROMTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.place = pathlib.Path(folder.name).resolve()
        for name in ("bin", "etc", "firmware", "another", "images/default", "tmp"):
            (self.place / name).mkdir(parents=True)
        self.firmware, self.images = self.place / "firmware", self.place / "images/default"
        (self.firmware / "config.txt").write_text("kernel=macos.img\n")
        program = self.place / "program"
        program.write_text(PROGRAM.replace("@PYTHON@", sys.executable).replace("@PLACE@", str(self.place)).replace("@HELPER@", str(HELPER)).replace("@IMAGES@", str(IMAGES["2026-12-02"].parent)))
        program.chmod(0o755)
        for name in HARMLESS:
            (self.place / "bin" / name).symlink_to(next(f"{place}/{name}" for place in ("/usr/bin", "/bin") if os.path.exists(f"{place}/{name}")))
        for name in "id stat helper diskutil umount install curl mv cp rm sysctl".split():
            (self.place / "bin" / name).symlink_to(program)
        # macOS's own does not look at TMPDIR, and then nobody would see what is left behind.
        (self.place / "bin/mktemp").write_text(f"#!/bin/sh\nexec /usr/bin/mktemp \"$@\" {self.place}/tmp/tmp.XXXXXXXX\n")
        (self.place / "bin/mktemp").chmod(0o755)
        for folder_, name in (("rpi-eeprom", "rpi-eeprom-config"), ("rpi-eeprom", "rpi-eeprom-update"), ("rpi-eeprom", "start-partition.sh"), ("raspi-config", "raspi-config")):
            text = (HERE / folder_ / name).read_text()
            for old, new in (("PATH=/usr/bin:/bin:/usr/sbin:/sbin\n", "PATH=@/bin\n"), ("=/usr/local/bin/", "=@/bin/"), ("/usr/local/libexec/PiUtilities/raspi-config-helper", "@/bin/helper"), ("/usr/local/libexec/PiUtilities/join-wifi.sh", "@/bin/join-wifi.sh"), ("/etc/default", "@/etc"), ("/etc/sudoers.d", "@/etc"), ("NOTE=/var/db/", "NOTE=@/db/"), ("AUTOMATIC=/Library/Preferences/", "AUTOMATIC=@/"),
                             ("FIRMWARE_ROOT=/usr/local/lib/firmware/raspberrypi/bootloader-2712", "FIRMWARE_ROOT=@/images"), ("FIRMWARE_BACKUP_DIR=/usr/local/var", "FIRMWARE_BACKUP_DIR=@/var"), ("/dev/tty", "@/tty"), ("-user root", f"-user {os.getuid()}")):
                text = text.replace(old, new.replace("@", str(self.place)))
            # Nothing of this Mac's own may be left in it, but for reading.
            self.assertEqual([one for one in re.findall(r"(?<![\w@.~])/(?:etc|var|usr/local|Library|System)/[\w./-]+", re.sub(r"(?m)^\s*#.*$", "", text))
                              if not one.startswith(("/System/Library/LaunchDaemons/", "/etc/localtime", "/var/db/timezone/zoneinfo/"))], [], name)
            (self.place / "bin" / name).write_text(text)
            (self.place / "bin" / name).chmod(0o755)
        self.plist("root", {"APFSPhysicalStores": [{"APFSPhysicalStore": "disk0s3"}]})
        self.plist("disk0s3", {"ParentWholeDisk": "disk0", "BusProtocol": "PCI-Express"})
        self.plist("physical", {"WholeDisks": ["disk0", "disk5"]})
        self.plist("disk5", {"BusProtocol": "USB"})
        self.partitions("Apple_KFS", "EFI", "Apple_APFS", "EFI")
        self.state = {"uid": "0", "owner": "0 644", "mode": "6", "now": str(NOW), "min": "0", "boot": "FIRST-START", "net": None, "spoil": False, "busy": False, "mounts": 0, "damage": "", "breaks": "", "cut": 0, "answers": [], "folders": {}}
        self.have("2026-12-02")

    def plist(self, name, value):
        (self.place / f"{name}.plist").write_bytes(plistlib.dumps(value))

    def partitions(self, *kinds):
        self.plist("list", {"AllDisksAndPartitions": [{"DeviceIdentifier": "disk0", "Partitions": [{"Content": kind, "DeviceIdentifier": f"disk0s{index + 1}"} for index, kind in enumerate(kinds)]}]})

    def have(self, *days):
        for day in days:
            (self.images / f"pieeprom-{day}.bin").write_bytes(IMAGES[day].read_bytes())

    def run_it(self, name, *words, **more):
        (self.place / "state.json").write_text(json.dumps(self.state))
        (self.place / "calls.txt").write_text("")
        for name_ in ("mounts.txt", "steps.txt", "boxes.txt", "given.txt"):
            (self.place / name_).unlink(missing_ok=True)
        done = subprocess.run([str(self.place / "bin" / name), *words], capture_output=True, text=True, stdin=subprocess.DEVNULL, env={"TMPDIR": str(self.place / "tmp"), "PATH": "/nowhere", **more}, timeout=60)
        self.calls = (self.place / "calls.txt").read_text()
        self.left = sorted((self.place / "tmp").iterdir())
        if done.returncode == 0 and not self.state["damage"]:
            self.assertEqual(self.left, [], "nothing is left behind")
        self.assertFalse((self.place / "mounted").exists(), "and nothing stays mounted")
        return done.returncode, done.stdout, done.stderr

    def on_drive(self):
        return sorted(one.name for one in self.firmware.iterdir())

    def settings_of(self, image):
        return subprocess.run([sys.executable, str(THEIRS / "rpi-eeprom-config"), str(image)], capture_output=True, text=True, check=True).stdout

    def test_same_images_as_theirs(self):
        config, ours, theirs = (self.place / name for name in ("boot.conf", "ours.bin", "theirs.bin"))
        for day, image in IMAGES.items():
            for text in (SETTINGS, "[all]\nBOOT_ORDER=0xf416\n", "[all]\n" + "X_Y=1\n" * 600):
                config.write_text(text)
                for more in ([], ["--timestamp", "1798560000"]):
                    self.assertEqual(self.run_it("rpi-eeprom-config", "--config", str(config), *more, "--out", str(ours), str(image))[0], 0)
                    subprocess.run([sys.executable, str(THEIRS / "rpi-eeprom-config"), "--config", str(config), *more, "--out", str(theirs), str(image)], check=True)
                    self.assertEqual(ours.read_bytes(), theirs.read_bytes(), f"{day} {more}")
            self.assertEqual(self.run_it("rpi-eeprom-config", str(image))[1], self.settings_of(image))
        self.assertEqual(self.run_it("rpi-eeprom-config")[1], SETTINGS)

    def test_what_config_refuses(self):
        broken = self.place / "broken.bin"
        for data, reason in ((b"x" * 100, "Expected size"), (b"\1" * (2 << 20), "corrupted")):
            broken.write_bytes(data)
            status, output, error = self.run_it("rpi-eeprom-config", str(broken))
            self.assertEqual((status, output), (1, ""))
            self.assertIn(reason, error)
        (self.place / "umlaut").write_bytes("[all]\nX=ä\n".encode())
        self.assertIn("ASCII", self.run_it("rpi-eeprom-config", "-c", str(self.place / "umlaut"), "-o", str(broken), str(IMAGES["2026-12-02"]))[2])
        self.assertEqual(self.run_it("rpi-eeprom-config", "--digest", "x", str(broken))[0], 2)

    def pending(self, order):
        """What lies on the partition is what the bootloader's self-update wants, with these settings."""
        self.assertEqual(self.on_drive(), ["config.txt", "pieeprom.sig", "pieeprom.upd"])
        data, lines = (self.firmware / "pieeprom.upd").read_bytes(), (self.firmware / "pieeprom.sig").read_text().splitlines()
        self.assertEqual((lines[0], lines[2], len(lines)), (hashlib.sha256(data).hexdigest(), "target-soc: 2712", 3))
        self.assertRegex(lines[1], r"^ts: \d{10}$")
        self.assertEqual(self.settings_of(self.firmware / "pieeprom.upd"), SETTINGS.replace("0xf461", order))

    def test_start_order(self):
        config = self.place / "boot.conf"
        config.write_text(SETTINGS.replace("0xf461", "0xf416"))
        status, output, error = self.run_it("rpi-eeprom-config", "--apply", str(config))
        self.assertEqual(status, 0, output + error)
        self.assertIn("EEPROM updates pending. Please reboot to apply the update.", output)
        self.pending("0xf416")
        self.assertRegex(self.calls, r"mount nobrowse -mountPoint \S+ disk0s2\n", "the first EFI partition")
        self.assertEqual((self.place / "var/lib/raspberrypi/bootloader/backup").stat().st_mode & 0o777, 0o700)
        self.assertEqual([one.read_text() for one in (self.place / "var/lib/raspberrypi/bootloader/backup").iterdir()], [SETTINGS])
        # One change after the other, before the restart: the editor sees the pending settings.
        status, output, error = self.run_it("rpi-eeprom-config", "--edit", EDITOR="/usr/bin/sed -i '' -e s/0xf416/0xf146/", PATH="/usr/bin:/bin")
        self.assertEqual(status, 0, output + error)
        self.pending("0xf146")
        self.assertEqual(self.run_it("rpi-eeprom-update", "-r")[0], 0)
        self.assertEqual(self.on_drive(), ["config.txt"])
        self.assertNotEqual(self.run_it("rpi-eeprom-config", "--edit", EDITOR="/usr/bin/false")[0], 0)
        self.assertEqual(self.on_drive(), ["config.txt"])

    def test_wrong_partition(self):
        """In each of these nothing may be written."""
        cases = {"started from a card": lambda: self.state.update(mode="1"), "not known from where": lambda: self.state.update(mode=""), "no EFI partition": lambda: self.partitions("Apple_KFS", "Apple_APFS"),
                 "two of them with config.txt": lambda: (self.place / "another/config.txt").write_text("x"), "no config.txt": lambda: (self.firmware / "config.txt").unlink(), "another drive of this kind": lambda: self.plist("disk5", {"BusProtocol": "PCI-Express"}), "a link for config.txt": lambda: ((self.firmware / "config.txt").unlink(), (self.firmware / "config.txt").symlink_to("/etc/hosts")),
                 "macOS on two drives": lambda: self.plist("root", {"APFSPhysicalStores": [{"APFSPhysicalStore": "disk0s3"}, {"APFSPhysicalStore": "disk4s1"}]})}
        for name, change in cases.items():
            with self.subTest(name):
                self.setUp()
                change()
                before = self.on_drive()
                status, output, error = self.run_it("rpi-eeprom-update", "-f", str(IMAGES["2026-12-02"]))
                self.assertEqual((status, self.on_drive()), (2, before), output + error)
                self.assertIn("Nothing was changed", error)

    def test_usb_current(self):
        """One line of config.txt, and every other as it was."""
        file, old = self.firmware / "config.txt", self.firmware / "config.txt.old"
        on, both = "usb_max_current_enable=1\n", "kernel=macos.img\nos_check=0\n[all]\nenable_jtag_gpio=1\n"
        for before, after in ((both, both + on), ("kernel=macos.img\n[pi4]\n" + on, "kernel=macos.img\n[pi4]\n" + on + "[all]\n" + on), ("usb_max_current_enable=0\nkernel=macos.img\n", on + "kernel=macos.img\n"),
                              ("kernel=macos.img\n#" + on, "kernel=macos.img\n#" + on + on), ("kernel=macos.img", "kernel=macos.img\n" + on)):
            with self.subTest(before):
                file.write_text(before)
                status, output, error = self.run_it("raspi-config", "nonint", "do_usb_current", "0")
                self.assertEqual((status, file.read_text(), old.read_text()), (0, after, before), output + error)
                self.assertEqual(self.on_drive(), ["config.txt", "config.txt.old"])
        file.write_text(both + on)
        self.assertEqual((self.run_it("raspi-config", "nonint", "do_usb_current", "1")[0], file.read_text()), (0, both))
        old.unlink()
        self.assertEqual((self.run_it("raspi-config", "nonint", "do_usb_current", "1")[0], self.on_drive()), (0, ["config.txt"]), "it was so already")
        for part, status_ in (("[pi5]", 1), ("[gpio4=1]", 1), ("[cm4]", 0), ("[pi400]", 0)):
            file.write_text(f"kernel=macos.img\n{part}\nusb_max_current_enable=0\n")
            status, output, error = self.run_it("raspi-config", "nonint", "do_usb_current", "0")
            self.assertEqual(status, status_, error)
            if status_:
                self.assertIn(part, error)
                self.assertNotIn("enable=1", file.read_text())
        old.unlink()
        file.write_text(both)
        # From a card, or without a right to write: the file is as it was.
        self.state["mode"] = "1"
        self.assertEqual((self.run_it("raspi-config", "nonint", "do_usb_current", "0")[0], file.read_text()), (1, both))
        self.state["mode"] = "6"
        self.firmware.chmod(0o555)
        try:
            self.assertEqual((self.run_it("raspi-config", "nonint", "do_usb_current", "0")[0], file.read_text(), self.on_drive()), (1, both, ["config.txt"]))
        finally:
            self.firmware.chmod(0o755)

    def test_config_txt_when_it_goes_wrong(self):
        """Whatever happens, there is a whole config.txt afterwards, or it says loudly that there is none."""
        file, text = self.firmware / "config.txt", "kernel=macos.img\nos_check=0\n"
        def change():
            file.unlink(missing_ok=True)
            file.write_text(text)
            return self.run_it("raspi-config", "nonint", "do_usb_current", "0")
        for state in ({"damage": "config.txt.new"}, {"damage": "config.txt.old.new"}, {"breaks": "config.txt.old"}, {"breaks": "config.txt"}):
            with self.subTest(state):
                self.state.update(damage="", breaks="")
                self.state.update(state)
                status, _, error = change()
                self.assertEqual((status, file.read_text()), (1, text), error)
                self.assertNotIn("DO NOT RESTART", error)
                if state.get("damage", "").endswith(".new"):
                    self.assertNotIn("\nmv ", self.calls, "what the drive has spoilt never gets its name")
                self.assertEqual([one for one in self.on_drive() if one.endswith(".new")], [])
        # A drive that spoils it each time, and one that doesn't come back
        self.state.update(damage="config.txt", breaks="")
        self.assertIn("DO NOT RESTART", change()[2])
        self.assertIn(text, [one.read_text() for one in self.left if one.is_file()], "the old one is still somewhere")
        for one in self.left:
            one.unlink() if one.is_file() else one.rmdir()
        self.state.update(damage="", mounts=4)
        status, _, error = change()
        self.assertEqual(status, 1)
        self.assertIn("DO NOT RESTART", error)

    def test_no_restart_is_offered_then(self):
        """Although a change after it wants one. The first run shows that it is offered otherwise."""
        for damage, offered in (("", True), ("config.txt", False)):
            with self.subTest(damage):
                (self.firmware / "config.txt").write_text("kernel=macos.img\n")
                order, usb = ["6 x", "A4 Boot Order", "B2 NVMe/USB Boot"], ["4 x", "P4 USB Current", 0]
                self.state.update(damage=damage, answers=[*usb, *order, 1, 1])
                self.run_it("raspi-config")
                boxes = (self.place / "boxes.txt").read_text().splitlines()
                self.assertEqual([one for one in boxes if "Would you like to reboot now?" in one] != [], offered, boxes)
                self.assertEqual("DO NOT RESTART" in boxes[-1], not offered)
                for one in self.left:
                    one.unlink() if one.is_file() else one.rmdir()
        self.assertNotIn("\nshutdown ", self.calls)

    def cut_everywhere(self, *command):
        """Runs it with the power gone at the first step on the drive, at the second and so on, until it comes through. Gives what the drive has each time."""
        for step in range(1, 40):
            self.state["cut"] = step
            status, _, _ = self.run_it(*command)
            steps = len((self.place / "steps.txt").read_text())
            yield step, {one.name: one.read_bytes() for one in self.firmware.iterdir()}
            for one in self.left:
                one.unlink() if one.is_file() else one.rmdir()
            if steps < step:
                self.assertEqual(status, 0)
                self.assertGreater(step, 4)
                return
        self.fail("it never came through")

    def test_power_cut_in_config_txt(self):
        old, new = b"kernel=macos.img\n", b"kernel=macos.img\nusb_max_current_enable=1\n"
        (self.firmware / "config.txt").write_bytes(old)
        found = []
        for step, files in self.cut_everywhere("raspi-config", "nonint", "do_usb_current", "0"):
            with self.subTest(step):
                self.assertIn(files["config.txt"], (old, new), "whole, whenever it was")
                found.append(files["config.txt"])
            for name in files:
                (self.firmware / name).unlink()
            (self.firmware / "config.txt").write_bytes(old)
        self.assertEqual((found[0], found[-1]), (old, new))

    def test_power_cut_in_an_update(self):
        """The bootloader takes an image only with its hash. At no step may it find one that fits and is not whole. Another update is waiting already."""
        def waiting():
            for one in self.firmware.iterdir():
                one.unlink()
            for name, data in first.items():
                (self.firmware / name).write_bytes(data)
        self.assertEqual(self.run_it("raspi-config", "nonint", "do_boot_order", "B2")[0], 0)
        first = {one.name: one.read_bytes() for one in self.firmware.iterdir()}
        takes = []
        for step, files in self.cut_everywhere("rpi-eeprom-update", "-d", "-f", str(IMAGES["2026-12-02"])):
            with self.subTest(step):
                self.assertEqual(files["config.txt"], first["config.txt"])
                image, signature = files.get("pieeprom.upd"), files.get("pieeprom.sig", b"").decode()[:64]
                fits = image is not None and hashlib.sha256(image).hexdigest() == signature
                self.assertTrue(not fits or len(image) == 2 << 20)
                takes.append("old" if fits and image == first["pieeprom.upd"] else "new" if fits else "none")
            waiting()
        self.assertEqual((takes[0], takes[-1]), ("old", "new"))
        self.assertEqual(sorted(takes, key=["old", "none", "new"].index), takes, "first the old one, then perhaps none, then the new one")

    def test_links(self):
        """macOS follows them on FAT too, and this runs as root."""
        outside = self.place / "outside"
        for name in ("config.txt.old", "config.txt.new", "config.txt.old.new"):
            outside.write_text("mine")
            (self.firmware / name).symlink_to(outside)
            self.run_it("raspi-config", "nonint", "do_usb_current", "0")
            self.assertEqual(outside.read_text(), "mine", name)
            (self.firmware / name).unlink(missing_ok=True)
            (self.firmware / "config.txt").write_text("kernel=macos.img\n")
        for name in ("pieeprom.upd", "pieeprom.sig", "pieeprom.upd.new"):
            (self.firmware / name).symlink_to(outside)
            self.run_it("rpi-eeprom-update", "-f", str(IMAGES["2026-12-02"]))
            self.assertEqual(outside.read_text(), "mine", name)
            self.run_it("rpi-eeprom-update", "-r")
            self.assertEqual(self.on_drive(), ["config.txt", "config.txt.old"])

    def test_update_when_it_goes_wrong(self):
        for state in ({"damage": "pieeprom.upd.new"}, {"damage": "pieeprom.upd"}, {"breaks": "pieeprom.upd"}):
            with self.subTest(state):
                self.state.update(damage="", breaks="")
                self.state.update(state)
                status, _, error = self.run_it("rpi-eeprom-update", "-f", str(IMAGES["2026-12-02"]))
                self.assertEqual((status, self.on_drive()), (2, ["config.txt"]), error)
                if state.get("damage", "").endswith(".new"):
                    self.assertIn("Nothing was changed there", error)
                    self.assertNotIn("\nmv ", self.calls)
                else:
                    self.assertIn("The bootloader stays as it is", error)
        self.state.update(damage="", breaks="", busy=True)
        (self.place / "mounted").write_text(str(self.place / "Volumes"))
        (self.place / "which").write_text("disk0s2")
        (self.place / "Volumes").symlink_to(self.firmware)
        (self.place / "state.json").write_text(json.dumps(self.state))
        done = subprocess.run([str(self.place / "bin/rpi-eeprom-update"), "-f", str(IMAGES["2026-12-02"])], capture_output=True, text=True, env={"TMPDIR": str(self.place / "tmp")})
        self.assertIn("is in use", done.stderr)
        self.assertEqual(self.on_drive(), ["config.txt"])

    def test_what_waited_still_does(self):
        """The new files can't even be copied, or come back different: then the update from before is not touched."""
        self.assertEqual(self.run_it("raspi-config", "nonint", "do_boot_order", "B2")[0], 0)
        first = {one.name: one.read_bytes() for one in self.firmware.iterdir()}
        for state in ({"damage": "pieeprom.upd.new"}, {"cut": 3}):
            with self.subTest(state):
                self.state.update(damage="", cut=0)
                self.state.update(state)
                status, _, error = self.run_it("raspi-config", "nonint", "do_power_off_on_halt", "B1")
                self.assertNotEqual(status, 0)
                self.assertIn("an update that was waiting still does", error)
                self.assertEqual({one.name: one.read_bytes() for one in self.firmware.iterdir() if not one.name.endswith(".new")}, first)
        self.state.update(damage="", cut=0)
        self.assertEqual(self.run_it("raspi-config", "nonint", "do_power_off_on_halt", "B1")[0], 0)
        self.assertEqual(self.settings_of(self.firmware / "pieeprom.upd"), SETTINGS.replace("0xf461", "0xf146") + "POWER_OFF_ON_HALT=1\nWAKE_ON_GPIO=0\n")

    def test_macos_has_made_a_partition_too(self):
        """The first EFI partition is empty, and the one of the Pi comes after it."""
        (self.firmware / "config.txt").rename(self.place / "another/config.txt")
        self.assertEqual(self.run_it("raspi-config", "nonint", "do_usb_current", "0")[0], 0)
        self.assertEqual((self.place / "another/config.txt").read_text(), "kernel=macos.img\nusb_max_current_enable=1\n")
        self.assertEqual(self.on_drive(), [])

    def test_the_menu_says_why(self):
        """No image of the version that runs is a question, and any other failure is said as it is."""
        for state, words, asks in (({"now": "1700000000"}, "was not found", True), ({"mode": "1"}, "not clear which one it is", False)):
            with self.subTest(words):
                self.setUp()
                self.state.update(state, answers=["6 x", "A5 Bootloader Version", "E2 Default", 0, 1, 1, 1])
                self.run_it("raspi-config")
                boxes = (self.place / "boxes.txt").read_text()
                self.assertIn(words, boxes)
                self.assertEqual("anyway?" in boxes, asks)

    def test_one_change_after_the_other(self):
        """The first must not be lost, whatever the second is."""
        wanted = SETTINGS.replace("0xf461", "0xf146")
        self.assertEqual(self.run_it("raspi-config", "nonint", "do_boot_order", "B2")[0], 0)
        self.assertEqual(self.settings_of(self.firmware / "pieeprom.upd"), wanted)
        status, output, error = self.run_it("raspi-config", "nonint", "do_power_off_on_halt", "B1")
        self.assertEqual(status, 0, output + error)
        self.assertEqual(self.settings_of(self.firmware / "pieeprom.upd"), wanted + "POWER_OFF_ON_HALT=1\nWAKE_ON_GPIO=0\n")
        # Nothing newer: what waits goes on waiting.
        self.assertIn("not known whether", self.run_it("rpi-eeprom-update", "-a")[1])
        self.assertEqual(self.on_drive(), ["config.txt", "pieeprom.sig", "pieeprom.upd"])
        # A refused downgrade leaves it, too, and another version takes the settings along.
        self.assertEqual(self.run_it("rpi-eeprom-update", "-f", str(IMAGES["2026-11-16"]))[0], 2)
        self.assertEqual(self.on_drive(), ["config.txt", "pieeprom.sig", "pieeprom.upd"])
        self.assertEqual(self.run_it("rpi-eeprom-update", "-y", "-f", str(IMAGES["2026-11-16"]))[0], 0)
        self.assertEqual(self.settings_of(self.firmware / "pieeprom.upd"), wanted + "POWER_OFF_ON_HALT=1\nWAKE_ON_GPIO=0\n")
        # Settings changed now go with the version that waits, and not with the one that runs.
        self.have("2026-11-16")
        self.assertEqual(self.run_it("raspi-config", "nonint", "do_network_install_ui", "B2")[0], 0)
        self.assertIn(b"BUILD_TIMESTAMP=1794856791", (self.firmware / "pieeprom.upd").read_bytes())

    def test_two_menus_before_one_restart(self):
        """The start order, then the network install page: as on Linux, "on demand" takes the line out."""
        for order in (("do_boot_order", "do_network_install_ui"), ("do_network_install_ui", "do_boot_order")):
            with self.subTest(order):
                self.assertEqual(self.run_it("rpi-eeprom-update", "-r")[0], 0)
                for word in order:
                    status, output, error = self.run_it("raspi-config", "nonint", word, "B2")
                    self.assertEqual(status, 0, error)
                    self.assertIn("CREATED UPDATE", output, "each of them writes, and shows it")
                self.assertEqual(self.settings_of(self.firmware / "pieeprom.upd"), "[all]\nBOOT_UART=1\nBOOT_ORDER=0xf146\n")

    def test_no_number_of_this_start(self):
        """Then nothing is known to wait: an update of an earlier start would look the same."""
        self.assertEqual(self.run_it("raspi-config", "nonint", "do_boot_order", "B1")[0], 0)
        self.assertIn("0xf461", self.run_it("rpi-eeprom-update", "-P")[1])
        self.state["boot"] = ""
        self.assertEqual(self.run_it("raspi-config", "nonint", "do_boot_order", "B2")[0], 0)
        self.assertEqual(self.run_it("rpi-eeprom-update", "-P")[:2], (0, ""))

    def test_no_image_of_this_version(self):
        self.state["now"] = "1700000000"
        status, output, error = self.run_it("rpi-eeprom-update", "-L")
        self.assertEqual((status, output), (4, ""), "never the newest in its place")
        self.assertNotEqual(self.run_it("raspi-config", "nonint", "do_boot_order", "B2")[0], 0)
        self.assertEqual(self.on_drive(), ["config.txt"])

    def test_what_is_refused(self):
        image = str(IMAGES["2026-12-02"])
        (self.firmware / "config.txt").write_text("bootloader_update=0\n")
        self.assertIn("bootloader_update=0", self.run_it("rpi-eeprom-update", "-f", image)[2])
        (self.firmware / "config.txt").write_text("kernel=macos.img\n")
        self.state["min"] = "9"
        self.assertIn("not supported by this device", self.run_it("rpi-eeprom-update", "-f", image)[2])
        self.state["min"] = "3"
        self.state["uid"] = "501"
        self.assertIn("Must be run as root", self.run_it("rpi-eeprom-update", "-f", image)[2])
        self.state["uid"] = "0"
        self.assertEqual(self.run_it("rpi-eeprom-update", "-f", str(IMAGES["2026-11-16"]))[0], 2, "an older one, and nobody to ask")
        self.assertEqual(self.on_drive(), ["config.txt"])
        self.assertEqual(self.run_it("rpi-eeprom-update", "-y", "-f", str(IMAGES["2026-11-16"]))[0], 0)
        self.assertEqual(self.settings_of(self.firmware / "pieeprom.upd"), SETTINGS, "the settings stay with another version")

    def test_firmware_update(self):
        for one in self.images.iterdir():
            one.unlink()
        self.have("2026-11-16")
        self.state["now"] = subprocess.run([str(HELPER), "image-time", str(IMAGES["2026-11-16"])], capture_output=True, text=True).stdout.strip()
        data = IMAGES["2026-12-02"].read_bytes()
        blob = hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()
        self.state["net"] = [{"name": "recovery.bin", "size": 5, "sha": "0"}, {"name": "pieeprom-2026-12-02.bin", "size": len(data), "sha": blob}, {"name": "pieeprom-2026-11-16.bin", "size": len(data), "sha": "1"}]
        self.state["spoil"] = True
        status, output, error = self.run_it("rpi-eeprom-update")
        self.assertEqual(status, 2, "a spoilt file does not count, and nothing is up to date for it")
        self.assertIn("came differently", error)
        self.assertIn("not known whether there is a newer version", output)
        self.assertEqual([one.name for one in self.images.iterdir()], ["pieeprom-2026-11-16.bin"])
        self.assertIn("curl", self.calls)
        self.state["spoil"] = False
        status, output, error = self.run_it("rpi-eeprom-update")
        self.assertEqual((status, self.on_drive()), (1, ["config.txt"]), "it only says so")
        self.assertIn("*** UPDATE AVAILABLE ***", output)
        self.assertIn(f"({NOW})", output)
        status, output, error = self.run_it("rpi-eeprom-update", "-a")
        self.assertEqual(status, 0, output + error)
        self.pending("0xf461")
        self.assertIn(b"VERSION:8f766213", (self.firmware / "pieeprom.upd").read_bytes())
        # After the restart
        self.state["now"], self.state["boot"] = str(NOW), "SECOND-START"
        self.assertEqual(self.run_it("rpi-eeprom-update", "-P")[1], "", "it has had its turn")
        status, output, error = self.run_it("rpi-eeprom-update", "-a")
        self.assertEqual((status, self.on_drive()), (0, ["config.txt"]))
        self.assertIn("BOOTLOADER: up to date", output)
        self.state["net"] = None
        status, output, error = self.run_it("rpi-eeprom-update")
        self.assertEqual((status, "up to date" in output, "curl" in self.calls), (0, True, False), "the list is not an hour old")
        kept = self.place / "images/list-default.json"
        # Too old, and from the future, as on a Pi whose clock starts behind the time
        for when in (1, time.time() + 1_000_000):
            os.utime(kept, (when, when))
            for words in ([], ["-a"]):
                status, output, error = self.run_it("rpi-eeprom-update", *words)
                self.assertEqual((status, "up to date" in output), (2, False))
                self.assertIn("could not be read", error)
        # A fresh list, and nobody knows which version runs
        os.utime(kept)
        self.state["now"] = ""
        for words in ([], ["-a"]):
            status, output, error = self.run_it("rpi-eeprom-update", *words)
            self.assertEqual((status, "up to date" in output), (2, False))
            self.assertIn("Unable to determine the current bootloader version", error)
        # A link in its place is not followed.
        self.state["now"] = str(NOW)
        kept.rename(self.place / "elsewhere")
        kept.symlink_to(self.place / "elsewhere")
        self.assertEqual(self.run_it("rpi-eeprom-update")[0], 2)
        kept.unlink()
        self.state["uid"] = "501"
        status, output, error = self.run_it("rpi-eeprom-update")
        self.assertEqual((status, "up to date" in output, "With sudo it looks" in output), (2, False, True))

    def test_who_may_put_images_there(self):
        for folders in ({"default": "501 755"}, {"images": "0 777"}, {"images": "0 775"}, {self.place.name: "501 755"}):
            with self.subTest(folders):
                self.state["folders"] = folders
                for words in (["-l"], ["-a"], ["-f", str(IMAGES["2026-12-02"])]):
                    status, output, error = self.run_it("rpi-eeprom-update", *words)
                    self.assertEqual((status, output, self.on_drive()), (2, "", ["config.txt"]))
                    self.assertIn("somebody else than root", error)
        # An update that waits can be taken back all the same.
        self.state["folders"] = {}
        self.assertEqual(self.run_it("raspi-config", "nonint", "do_boot_order", "B1")[0], 0)
        self.assertEqual(self.on_drive(), ["config.txt", "pieeprom.sig", "pieeprom.upd"])
        self.state["folders"] = {"images": "0 777"}
        self.assertEqual((self.run_it("rpi-eeprom-update", "-r")[0], self.on_drive()), (0, ["config.txt"]))
        self.state["folders"] = {}
        # One that doesn't begin at the top is refused, and not looked at for ever.
        (self.place / "etc/rpi-eeprom-update").write_text("FIRMWARE_ROOT=images\n")
        self.assertEqual(self.run_it("rpi-eeprom-update", "-l")[0], 2)
        (self.place / "etc/rpi-eeprom-update").unlink()
        self.images.rename(self.place / "real")
        self.images.symlink_to(self.place / "real")
        self.assertEqual(self.run_it("rpi-eeprom-update", "-l")[0], 2, "a link")

    def test_images_on_this_mac(self):
        self.have("2026-11-29")
        self.assertTrue(self.run_it("rpi-eeprom-update", "-l")[1].endswith("pieeprom-2026-12-02.bin\n"))
        self.state["now"] = subprocess.run([str(HELPER), "image-time", str(IMAGES["2026-11-29"])], capture_output=True, text=True).stdout.strip()
        self.assertTrue(self.run_it("rpi-eeprom-update", "-L")[1].endswith("pieeprom-2026-11-29.bin\n"))
        (self.place / "etc/rpi-eeprom-update").write_text('FIRMWARE_RELEASE_STATUS="latest"\n')
        self.assertIn("RELEASE: latest", self.run_it("rpi-eeprom-update")[1])
        self.state["owner"] = "501 644"
        status, output, error = self.run_it("rpi-eeprom-update")
        self.assertIn("RELEASE: default", output)
        self.assertIn("not used", error)


if __name__ == "__main__":
    unittest.main()
