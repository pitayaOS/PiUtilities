#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
"""check_instructions.py <binary>...: fails if a program has instructions that the Pi 5's Cortex-A76 lacks.

The Cortex-A76 is ARMv8.2 with atomics, half precision, dot product and LDAPR. Swift compiles for Apple's M1, which is newer. Pointer
authentication is let through only in the forms that older processors ignore."""
import re
import subprocess
import sys

MISSING = re.compile("|".join((
    r"ldapur\w*|stlur\w*",                      # 8.4: acquire and release with an offset
    r"fjcvtzs",                                 # 8.3: JavaScript's conversion
    r"fcmla|fcadd",                             # 8.3: complex numbers
    r"eor3|rax1|xar|bcax|sha512\w*|sm[34]\w*",  # SHA-3, SHA-512, SM3, SM4
    r"cfinv|rmif|setf8|setf16|axflag|xaflag",   # 8.4, 8.5: flags
    r"frint(32|64)[xz]",                        # 8.5
    r"[us]mmla|usmmla|usdot|sudot|bf\w+mmla|bfdot|bfcvt\w*|bfmlal\w*",
    r"fmlal2?|fmlsl2?",                         # half precision, widening
    r"irg|gmi|subp|stz?2?g|ldg",                # memory tagging
    r"reta[ab]|bra[ab]z?|blra[ab]z?|eret[ab]+|ldra[ab]|(pac|aut)[id]z?[ab]|xpac[id]|pacga",
    r"wfet|wfit|ld64b|st64b\w*|cpy\w+|set[pme]\w*|<unknown>",
)))


def check(binary):
    text = subprocess.run(["xcrun", "llvm-objdump", "-d", "--no-show-raw-insn", binary], capture_output=True, text=True, check=True).stdout
    count, bad, where = 0, {}, ""
    for line in text.splitlines():
        if m := re.match(r"[0-9a-f]+ <(.*)>:", line):
            where = m[1]
        elif m := re.match(r"\s*[0-9a-f]+:\s+(\S+)", line):
            count += 1
            name = m[1].split(".")[0]           # the disassembler writes `eor3.16b`
            if MISSING.fullmatch(name):
                bad.setdefault(name, []).append(where)
    if count < 100:
        sys.exit(f"error: only {count} instructions found in {binary}: the disassembly is not to be trusted")
    for name, places in sorted(bad.items()):
        print(f"error: {name}, {len(places)} times, first in {places[0]}")
    print(f"{binary}: {count} instructions, {sum(map(len, bad.values()))} that a Cortex-A76 lacks")
    return not bad


if __name__ == "__main__":
    if not all([check(binary) for binary in sys.argv[1:]]):
        sys.exit(1)
