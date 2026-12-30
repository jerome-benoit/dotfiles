#!/usr/bin/env python3
"""Read the KFD targets visible to the caller."""

import errno
from pathlib import Path
import sys
from typing import List, Optional, Tuple


def gpu_id(node: Path) -> Optional[int]:
    with (node / "gpu_id").open("rb") as stream:
        try:
            value = stream.readline().rstrip(b"\n")
        except OSError as error:
            # KFD rejects reads of nodes hidden by the device cgroup. An
            # error opening the file is not that signal.
            if error.errno == errno.EPERM:
                return None
            raise
    if not value.isdigit():
        raise ValueError("invalid GPU ID")
    return int(value)


def gfx_target(node: Path) -> str:
    with (node / "properties").open("rb") as stream:
        for line in stream:
            fields = line.split()
            if fields and fields[0] == b"gfx_target_version":
                if len(fields) == 2 and fields[1].isdigit() and len(fields[1]) <= 9:
                    major, remainder = divmod(int(fields[1]), 10000)
                    minor, stepping = divmod(remainder, 100)
                    if major > 0 and minor < 16 and stepping < 16:
                        return f"gfx{major}{minor:x}{stepping:x}"
                break
    raise ValueError("missing or invalid GFX target")


def snapshot_kfd(topology: Path) -> Tuple[List[str], bool]:
    generation_file = topology / "generation_id"
    nodes = topology / "nodes"
    try:
        generation = generation_file.read_bytes().strip()
        if not generation.isdigit():
            return [], False
        inventory = sorted(nodes.iterdir())
    except OSError:
        return [], False

    targets: List[str] = []
    complete = True
    for node in inventory:
        try:
            if gpu_id(node) in (None, 0):
                continue
            target = gfx_target(node)
        except (OSError, ValueError):
            complete = False
            continue
        if target not in targets:
            targets.append(target)

    if complete:
        try:
            # Bracket enumeration and reads; do not certify an observed change.
            complete = (
                sorted(nodes.iterdir()) == inventory
                and generation_file.read_bytes().strip() == generation
            )
        except OSError:
            complete = False
    return targets, complete


if __name__ == "__main__":
    targets, complete = snapshot_kfd(Path(sys.argv[1]))
    print(",".join(targets))
    sys.exit(0 if complete else 1)
