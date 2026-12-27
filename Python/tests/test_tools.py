# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""The scripts in Tools"""
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

CHECK = pathlib.Path(__file__).resolve().parents[2] / "Tools/check_instructions.py"


@unittest.skipUnless(shutil.which("xcrun"), "needs Xcode")
class InstructionTests(unittest.TestCase):
    """A program with one instruction that the Cortex-A76 lacks would end there on a Pi, and not on the Mac that built it."""

    def check(self, *instructions):
        with tempfile.TemporaryDirectory() as folder:
            source, program = pathlib.Path(folder, "one.s"), pathlib.Path(folder, "one.o")
            source.write_text("_one:\n" + "\n".join(("nop",) * 100 + instructions) + "\n")
            subprocess.run(["xcrun", "clang", "-target", "arm64e-apple-macos26.5", "-c", source, "-o", program], check=True)
            return subprocess.run([sys.executable, CHECK, program], capture_output=True, text=True)

    def test_what_older_processors_ignore(self):
        done = self.check("paciasp", "autiasp", "pacibsp", "pacia1716", "xpaclri", "bfi x0, x1, #3, #4", "bfxil x0, x1, #3, #4", "ldapr x0, [x1]")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)

    def test_what_is_missing(self):
        for one in ("pacia x0, x1", "autdb x0, x1", "paciza x0", "xpacd x0", "pacga x0, x1, x2", "retaa", "ldapur x0, [x1, #8]", "fjcvtzs w0, d0"):
            with self.subTest(one):
                done = self.check(one)
                self.assertTrue(done.returncode == 1 and one.split()[0] in done.stdout, done.stdout + done.stderr)


if __name__ == "__main__":
    unittest.main()
