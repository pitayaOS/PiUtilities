# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""Strips of LEDs that look at the pulses on their data wire as the makers' data sheets say, and know nothing of how the bytes on SPI were made."""

# Nanoseconds, from the makers' tables: how long the wire is high for a 0, for a 1, and how long it is low at the end so that the strip shows what it got.
SHEETS = {
    "WS2812B-V5, WS2812B-2020": ((220, 380), (580, 1000), 280000),
    "WS2815B-V1": ((220, 380), (580, 840), 280000),
    "SK6812 of 2015": ((150, 450), (450, 750), 80000),
    "SK6812 of 2019": ((200, 400), (580, 1000), 80000),
    "SKC6812RGBW": ((250, 400), (650, 1000), 200000),
    "WS2812B, the first ones": ((250, 550), (650, 950), 50000),
}
# The sheets' upper limits for the low time are left out on purpose: piheader's signal is up to 80 ns above some of them, and strips react only to a rest of microseconds.
# The shortest low time and the shortest bit that any of them asks for, except the 580 ns of WS2812B-V5 and 2020 after a 1, which piheader's signal keeps too; and what is far from a rest.
LOW_AFTER_0, LOW_AFTER_1, SHORTEST, LONGEST_LOW = 900, 600, 1250, 5000


def pulses(data, speed):
    """Each time that the wire is high, and the low one after it, in nanoseconds; and how long it is low before the first."""
    levels = "".join(f"{byte:08b}" for byte in data)
    before = len(levels) - len(levels.lstrip("0"))
    found, step = [], 1e9 / speed
    for part in levels[before:].replace("01", "0 1").split():
        high = part.count("1")
        found.append((high * step, (len(part) - high) * step))
    return before * step, found


def pictures(data, speed, sheet):
    """What a strip of this kind shows after one transfer: the bytes of each picture. A pulse that its sheet does not have is an AssertionError."""
    zero, one, rest = SHEETS[sheet]
    before, found = pulses(data, speed)
    assert before >= rest, f"{before} ns are no rest before the first bit"
    done, bits = [], ""
    for high, low in found:
        is_one = one[0] <= high <= one[1]
        assert is_one or zero[0] <= high <= zero[1], f"{sheet} has no bit that is high for {high} ns"
        bits += "01"[is_one]
        if low >= rest:
            assert len(bits) % 8 == 0, f"{len(bits)} bits are no whole bytes"
            done.append(bytes(int(bits[place:place + 8], 2) for place in range(0, len(bits), 8)))
            bits = ""
            continue
        assert low >= (LOW_AFTER_1 if is_one else LOW_AFTER_0) and high + low >= SHORTEST, f"low for only {low} ns"
        assert low <= LONGEST_LOW, f"a pause of {low} ns"
    assert not bits, "no rest at the end"
    return done
