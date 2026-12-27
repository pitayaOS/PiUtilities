# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""What a line can be set to."""
import enum

__all__ = ["Bias", "Clock", "Direction", "Drive", "Edge", "Value"]


class Value(enum.Enum):
    """Logical: with active_low, ACTIVE is the low level."""
    INACTIVE = 0
    ACTIVE = 1


class Direction(enum.Enum):
    AS_IS = 1
    INPUT = 2
    OUTPUT = 3


class Bias(enum.Enum):
    AS_IS = 1
    UNKNOWN = 2
    DISABLED = 3
    PULL_UP = 4
    PULL_DOWN = 5


class Drive(enum.Enum):
    PUSH_PULL = 1
    OPEN_DRAIN = 2
    OPEN_SOURCE = 3


class Edge(enum.Enum):
    NONE = 0
    RISING = 1
    FALLING = 2
    BOTH = 3


class Clock(enum.Enum):
    MONOTONIC = 1
    REALTIME = 2
    HTE = 3
