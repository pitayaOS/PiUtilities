#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
"""Packs the Python modules for pip: make_wheels.py <libPiHeader.dylib> <folder>. It needs nothing but Python. The packages are not on PyPI: pip installs them from the folder.

Each module that others ask for by its name is a package with that name: rpi-lgpio needs one that is called lgpio.
"""
import base64
import hashlib
import pathlib
import re
import sys
import zipfile

source = pathlib.Path(__file__).resolve().parent.parent / "Python"
library, folder = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
version = re.search(r'__version__ = "(.+)"', (source / "piheader/__init__.py").read_text())[1]


def make(name, version, tag, summary, files, needs=()):
    info = f"{name}-{version}.dist-info"
    licence = "Apache-2.0" + {"piheader": " AND BSD-3-Clause", "smbus2": " AND MIT"}.get(name, "")    # CREDITS.md says why
    metadata = f"Metadata-Version: 2.1\nName: {name}\nVersion: {version}\nSummary: {summary}\nRequires-Python: >=3.9\nLicense: {licence}\n"
    files = {**files, f"{info}/METADATA": metadata + "".join(f"Requires-Dist: {need}\n" for need in needs),
             f"{info}/WHEEL": f"Wheel-Version: 1.0\nGenerator: make_wheels\nRoot-Is-Purelib: {str(tag.endswith('any')).lower()}\nTag: {tag}\n"}
    if name == "piheader":
        files[f"{info}/entry_points.txt"] = "[gpiozero_pin_factories]\nmacos = piheader.gpiozero:HeaderFactory\n"
    for notice in ("LICENSE", "NOTICE", "CREDITS.md"):
        files[f"{info}/licenses/{notice}"] = (source.parent / notice).read_bytes()
    record = ""
    path = folder / f"{name}-{version}-{tag}.whl"
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as wheel:
        def add(place, content):
            # Always the same time, so that the same content gives the same file.
            entry = zipfile.ZipInfo(place, (2026, 1, 1, 0, 0, 0))
            entry.external_attr, entry.compress_type = 0o644 << 16, zipfile.ZIP_DEFLATED
            wheel.writestr(entry, content)
        for place, content in files.items():
            content = content.encode() if isinstance(content, str) else content
            digest = base64.urlsafe_b64encode(hashlib.sha256(content).digest()).rstrip(b"=").decode()
            record += f"{place},sha256={digest},{len(content)}\n"
            add(place, content)
        add(f"{info}/RECORD", record + f"{info}/RECORD,,\n")
    print(path)


folder.mkdir(parents=True, exist_ok=True)
make("piheader", version, "py3-none-macosx_26_0_arm64", "The pins of the Raspberry Pi 5's header on macOS", {
    **{f"piheader/{file.name}": file.read_bytes() for file in sorted((source / "piheader").glob("*.py"))},
    "piheader/libPiHeader.dylib": library.read_bytes(),
    "piheader_start.py": (source / "piheader_start.py").read_bytes(),
    # Python 3.15 and later run the first, and then leave the second alone.
    "piheader.start": "piheader_start:begin\n",
    "piheader.pth": "import piheader_start; piheader_start.begin()\n",
})
make("lgpio", f"0.2.2.0+macos.{version}", "py3-none-any", "The calls of lgpio, for macOS on a Raspberry Pi 5", {"lgpio.py": (source / "lgpio.py").read_bytes()}, [f"piheader>={version}"])
make("smbus2", f"0.6.1+macos.{version}", "py3-none-any", "The calls of smbus2, for macOS on a Raspberry Pi 5",
     {place: (source / place).read_bytes() for place in ("smbus2/__init__.py", "smbus2/smbus2.py")}, [f"piheader>={version}"])
make("smbus", f"1.1.post2+macos.{version}", "py3-none-any", "The calls of smbus, for macOS on a Raspberry Pi 5", {"smbus.py": (source / "smbus.py").read_bytes()},
     [f"smbus2==0.6.1+macos.{version}"])
make("gpiod", f"2.6.0+macos.{version}", "py3-none-any", "The calls of gpiod, for macOS on a Raspberry Pi 5",
     {place: (source / place).read_bytes() for place in ("gpiod/__init__.py", "gpiod/line.py")}, [f"piheader>={version}"])
make("spidev", f"3.8+macos.{version}", "py3-none-any", "The calls of spidev, for macOS on a Raspberry Pi 5", {"spidev.py": (source / "spidev.py").read_bytes()},
     [f"piheader>={version}"])
