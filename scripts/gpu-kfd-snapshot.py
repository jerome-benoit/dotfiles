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


def node_property(node: Path, key: bytes) -> int:
    with (node / "properties").open("rb") as stream:
        for line in stream:
            fields = line.split()
            if fields and fields[0] == key:
                if len(fields) == 2 and len(fields[1]) <= 9 and fields[1].isdigit():
                    return int(fields[1])
                break
    raise ValueError(f"missing or invalid {key.decode()}")


def gfx_target(node: Path) -> str:
    major, remainder = divmod(node_property(node, b"gfx_target_version"), 10000)
    minor, stepping = divmod(remainder, 100)
    if major == 0 or minor >= 16 or stepping >= 16:
        raise ValueError("invalid GFX target")
    return f"gfx{major}{minor:x}{stepping:x}"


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

    # KFD can temporarily expose an empty directory while rebuilding the tree.
    if not inventory:
        return [], False

    targets: List[str] = []
    usable = True
    for node in inventory:
        try:
            identity = gpu_id(node)
            if identity is None:
                continue
            if identity == 0:
                # A GPU can be published before KFD assigns its ID.
                if node_property(node, b"simd_count") != 0:
                    usable = False
                continue
            target = gfx_target(node)
        except (OSError, ValueError):
            usable = False
            continue
        if target not in targets:
            targets.append(target)

    if usable:
        try:
            # KFD's generation detects some changes, not an atomic snapshot.
            usable = (
                sorted(nodes.iterdir()) == inventory
                and generation_file.read_bytes().strip() == generation
            )
        except OSError:
            usable = False
    return targets, usable


if __name__ == "__main__":
    targets, usable = snapshot_kfd(Path(sys.argv[1]))
    print(",".join(targets))
    sys.exit(0 if usable else 1)
