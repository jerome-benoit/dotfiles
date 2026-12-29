"""Check stable AoE host versions and order stable featured versions."""

import re

_NUMBER = r"(?:0|[1-9][0-9]{0,19})"
_CORE = rf"({_NUMBER})\.({_NUMBER})\.({_NUMBER})"
_VERSION = re.compile(rf"{_CORE}(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?")
_BOUND = re.compile(rf" *(>=|<) *{_CORE} *")


def _build_identifier(part):
    if part and not part.isdigit():
        return (1, part)
    digits = part.lstrip("0")
    # semver orders numeric build identifiers by value, then by original length.
    return (0, len(digits), digits, len(part))


def _version_core(parts):
    core = tuple(map(int, parts))
    if any(part >= 2**64 for part in core):
        raise ValueError(f"SemVer component exceeds u64: {'.'.join(parts)}")
    return core


def _stable_version(version):
    match = _VERSION.fullmatch(version)
    if not match:
        raise ValueError(f"expected stable SemVer, found {version!r}")
    return match


def version_key(version):
    """Match AoE's Rust semver Version::Ord for stable releases."""
    match = _stable_version(version)
    core = _version_core(match.group(1, 2, 3))
    build = (match[4] or "").split(".")
    return (*core, tuple(map(_build_identifier, build)))


def held_pin_version(plugin_id, pin):
    """Return the version to retain, if the pin explicitly holds it."""
    hold = pin.get("hold", False)
    if type(hold) is not bool:
        raise ValueError(f"{plugin_id}: hold must be a boolean")
    return pin["version"] if hold else None


def featured_version(versions, held_version=None):
    if held_version is None:
        return max(versions, key=version_key)
    version_key(held_version)
    if held_version not in versions:
        raise ValueError(f"held version {held_version} is absent from the featured index")
    return held_version


def stable_host_core(version):
    """Reject prerelease hosts, including AoE's special nightly case."""
    return _version_core(_stable_version(version).group(1, 2, 3))


def matches_stable_host(host, requirement):
    """Match only the explicit stable bounds used by the packaged plugins."""
    # Rust semver accepts more syntax. Do not guess its meaning or accept
    # non-ASCII whitespace, partial versions, or prerelease comparators.
    bounds = requirement.split(",", 2) if isinstance(requirement, str) else ()
    matches = tuple(_BOUND.fullmatch(bound) for bound in bounds)
    if not matches or len(matches) > 2 or not all(matches):
        raise ValueError(
            f"unsupported aoe_version {requirement!r}: expected one or two comma-separated "
            ">= or < bounds with full stable versions"
        )
    compatible = True
    for match in matches:
        op = match[1]
        bound = _version_core(match.group(2, 3, 4))
        compatible &= host >= bound if op == ">=" else host < bound
    return compatible
