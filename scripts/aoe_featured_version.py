"""Order stable featured versions like AoE's Rust semver Version::Ord."""

import re

_NUMBER = r"(?:0|[1-9][0-9]{0,19})"
_VERSION = re.compile(rf"({_NUMBER})\.({_NUMBER})\.({_NUMBER})(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?")


def _build_identifier(part):
    if part and not part.isdigit():
        return (1, part)
    digits = part.lstrip("0")
    # semver orders numeric build identifiers by value, then by original length.
    return (0, len(digits), digits, len(part))


def version_key(version):
    match = _VERSION.fullmatch(version)
    if not match:
        raise ValueError(f"expected stable featured version, found {version!r}")
    core = tuple(map(int, match.group(1, 2, 3)))
    if any(part >= 2**64 for part in core):
        raise ValueError(f"featured version component exceeds u64: {version!r}")
    build = (match[4] or "").split(".")
    return (*core, tuple(map(_build_identifier, build)))
