#!/usr/bin/env python3
"""Refresh the package catalog against the AoE revision selected in flake.lock."""

import argparse
import copy
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path
from urllib.request import urlopen

from aoe_featured_version import featured_version, matches_stable_host, stable_host_core, version_key
from aoe_plugin_dependencies import refresh_dependencies


ROOT = Path(__file__).resolve().parents[1]
AOE = "agent-of-empires/agent-of-empires"
OWNER = "agent-of-empires"
REV = re.compile(r"[0-9a-f]{40}")
REPO = re.compile(r"[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*")
TREE_HASH = re.compile(r"sha256:[0-9a-f]{64}")
NAR_HASH = re.compile(r"sha256-[A-Za-z0-9+/]{43}=")
HOST_API = re.compile(r"^pub const API_VERSION: u32 = ([1-9][0-9]{0,9});$", re.MULTILINE)
HOST_CAPABILITIES = re.compile(
    r"^pub const KNOWN_CAPABILITIES: &\[&str\] = &(\[[^\[\]]*\]);$", re.MULTILINE
)


class InvalidSource(ValueError):
    """The fetched source cannot represent an attested plugin tree."""


def run(*args):
    return subprocess.run(args, check=True, stdout=subprocess.PIPE, text=True, timeout=300).stdout


def upstream_file(revision, path):
    if not REV.fullmatch(revision):
        raise ValueError(f"invalid AoE revision: {revision!r}")
    url = f"https://raw.githubusercontent.com/{AOE}/{revision}/{path}"
    with urlopen(url, timeout=30) as response:
        return response.read().decode()


def featured(revision):
    return tomllib.loads(upstream_file(revision, "plugins/featured.toml"))["plugins"]


def _host_validator(revision):
    version = tomllib.loads(upstream_file(revision, "Cargo.toml"))["package"]["version"]
    host = stable_host_core(version)
    api_source = upstream_file(revision, "aoe-plugin-api/src/lib.rs")
    apis = HOST_API.findall(api_source)
    if len(apis) != 1 or int(apis[0]) >= 2**32:
        raise ValueError(f"cannot determine AoE plugin API version at {revision}")
    host_api = int(apis[0])
    capability_source = upstream_file(revision, "aoe-plugin-api/src/capability.rs")
    definitions = HOST_CAPABILITIES.findall(capability_source)
    if len(definitions) != 1:
        raise ValueError(f"cannot determine AoE plugin capabilities at {revision}")
    capabilities = tomllib.loads("capabilities = " + definitions[0])["capabilities"]
    if not all(isinstance(capability, str) for capability in capabilities):
        raise ValueError(f"invalid AoE plugin capabilities at {revision}")
    host_capabilities = frozenset(capabilities)

    def validate(plugin_id, manifest):
        context = f"{plugin_id} {manifest['version']}"
        api = manifest.get("api_version")
        # PluginManifest uses u32, rejects zero, and gates aoe_version on API 4.
        if type(api) is not int or not 1 <= api <= host_api:
            raise ValueError(f"{context}: api_version {api!r} is not supported (host supports 1..={host_api})")
        if "aoe_version" in manifest:
            requirement = manifest["aoe_version"]
            if api < 4:
                raise ValueError(f"{context}: aoe_version requires api_version >= 4")
            try:
                compatible = matches_stable_host(host, requirement)
            except ValueError as error:
                raise ValueError(f"{context}: {error}") from error
            if not compatible:
                raise ValueError(f"{context}: aoe_version {requirement!r} excludes pinned AoE {version}")
        requested = manifest.get("capabilities", [])
        if not isinstance(requested, list) or not all(isinstance(capability, str) for capability in requested):
            raise ValueError(f"{context}: capabilities must be an array of strings")
        unknown = set(requested) - host_capabilities
        if unknown:
            raise ValueError(f"{context}: unsupported capabilities: {', '.join(sorted(unknown))}")

    return validate


def featured_attestation(entry, source, held_version=None):
    if entry["source"] != source:
        raise ValueError(f"featured source changed: expected {source}, found {entry['source']}")
    versions = entry["versions"]
    version = featured_version(versions, held_version)
    digest = versions[version]
    if not TREE_HASH.fullmatch(digest):
        raise ValueError(f"invalid attestation for {source} {version}")
    return version, digest


def tag_commits(repo, version):
    url = f"https://github.com/{OWNER}/{repo}.git"
    tags = [f"refs/tags/{tag}" for tag in (f"v{version}", version)]
    patterns = [ref for tag in tags for ref in (tag, f"{tag}^{{}}")]
    refs = {
        ref: sha
        for line in run("git", "ls-remote", "--tags", url, *patterns).splitlines()
        for sha, ref in [line.split("\t")]
    }
    return tuple(dict.fromkeys(refs.get(f"{tag}^{{}}", refs[tag]) for tag in tags if tag in refs))


def prefetch(repo, revision):
    if not REV.fullmatch(revision):
        raise ValueError(f"invalid revision for {repo}: {revision!r}")
    url = f"https://github.com/{OWNER}/{repo}/archive/{revision}.tar.gz"
    result = json.loads(run("nix", "store", "prefetch-file", "--unpack", "--json", url))
    if not NAR_HASH.fullmatch(result["hash"]):
        raise ValueError(f"invalid Nix source hash for {repo} at {revision}")
    return Path(result["storePath"]), result["hash"]


def tree_hash(root):
    """Match aoe-plugin-api/src/integrity.rs (aoe-plugin-tree-hash-v1)."""
    files = []
    for directory, dirs, names in os.walk(root, onerror=raise_walk_error):
        directory = Path(directory)
        skipped = {".git", ".aoe-build"} if directory == root else {".git"}
        dirs[:] = [name for name in dirs if name not in skipped]
        for name in dirs:
            if (directory / name).is_symlink():
                raise InvalidSource(f"symlink in plugin source: {directory / name}")
        for name in names:
            if name in skipped:
                continue
            path = directory / name
            st = path.lstat()
            if stat.S_ISLNK(st.st_mode):
                raise InvalidSource(f"symlink in plugin source: {path}")
            if not stat.S_ISREG(st.st_mode):
                raise InvalidSource(f"non-regular file in plugin source: {path}")
            relative = path.relative_to(root).as_posix().replace("\\", "/").encode()
            files.append((relative, path, st.st_size))
    digest = hashlib.sha256(b"aoe-plugin-tree-hash-v1\0")
    for relative, path, size in sorted(files):
        digest.update(b"file\0" + relative + b"\0" + size.to_bytes(8, "little"))
        with path.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
    return f"sha256:{digest.hexdigest()}"


def raise_walk_error(error):
    raise error


def _attested_manifest(path, plugin_id, version, digest):
    if os.path.lexists(path / ".aoe-build"):
        raise InvalidSource(f"{plugin_id} {version} ships an unattested .aoe-build directory")
    if tree_hash(path) != digest:
        return None
    try:
        manifest = tomllib.loads((path / "aoe-plugin.toml").read_text())
    except (FileNotFoundError, UnicodeError, tomllib.TOMLDecodeError) as error:
        raise InvalidSource(f"{plugin_id} {version} has no valid manifest") from error
    if manifest.get("id") == plugin_id and manifest.get("version") == version:
        return manifest
    return None


def select_source(plugin_id, repo, version, digest):
    matches = []
    rejected = []
    for revision in tag_commits(repo, version):
        path, nar_hash = prefetch(repo, revision)
        try:
            manifest = _attested_manifest(path, plugin_id, version, digest)
            if manifest is not None:
                matches.append((revision, nar_hash, path, manifest))
        except InvalidSource as error:
            rejected.append(f"{revision}: {error}")
    if len(matches) != 1:
        detail = f" ({'; '.join(rejected)})" if rejected else ""
        raise ValueError(
            f"{plugin_id} {version}: expected one commit matching {digest}, found {len(matches)}{detail}"
        )
    return matches[0]


def selected_pins(pins, current):
    plugins = pins["plugins"]
    if current.keys() != plugins.keys():
        added = sorted(current.keys() - plugins.keys())
        removed = sorted(plugins.keys() - current.keys())
        raise ValueError(f"featured IDs changed (added: {added}, removed: {removed}); review the packaging recipes")
    for plugin_id, pin in plugins.items():
        repo = pin["repo"]
        if not REPO.fullmatch(repo):
            raise ValueError(f"invalid plugin repository: {repo!r}")
        hold = pin.get("hold", False)
        if type(hold) is not bool:
            raise ValueError(f"{plugin_id}: hold must be a boolean")
        target = featured_attestation(
            current[plugin_id], f"gh:{OWNER}/{repo}", pin["version"] if hold else None
        )
        if hold and pin["treeHash"] != target[1]:
            raise ValueError(f"{plugin_id}: held version's featured attestation changed")
        yield plugin_id, pin, target


def pinned_source(plugin_id, pin):
    path, nar_hash = prefetch(pin["repo"], pin["rev"])
    if nar_hash == pin["hash"]:
        manifest = _attested_manifest(path, plugin_id, pin["version"], pin["treeHash"])
        if manifest is not None:
            return path, manifest
    raise ValueError(f"{plugin_id}: fetched source does not match the recorded pin")


def verify_dependencies(pins, sources, *, root):
    if not sources:
        return
    expected = copy.deepcopy(pins)
    refresh_dependencies(expected, {pid: (path, path) for pid, path in sources.items()}, root=root, verify=True)
    if expected != pins:
        raise ValueError("AoE plugin dependency pins do not match the selected source locks")


def verify(pins, current, *, root, check_compatibility):
    selected = list(selected_pins(pins, current))
    for plugin_id, pin, target in selected:
        if (pin["version"], pin["treeHash"]) != target:
            raise ValueError(f"{plugin_id}: AoE plugin pins need refreshing")
    sources = {}
    for plugin_id, pin, _ in selected:
        path, manifest = pinned_source(plugin_id, pin)
        check_compatibility(plugin_id, manifest)
        sources[plugin_id] = path
    verify_dependencies(pins, sources, root=root)


def refresh(pins, previous, current, *, root, check_compatibility):
    changes = {}
    retained = {}
    for plugin_id, pin, new in selected_pins(pins, current):
        repo = pin["repo"]
        local = (pin["version"], pin["treeHash"])
        if local == new:
            path, manifest = pinned_source(plugin_id, pin)
            check_compatibility(plugin_id, manifest)
            retained[plugin_id] = path
            continue
        if plugin_id not in previous:
            raise ValueError(f"{plugin_id}: newly featured plugin requires a recipe review")
        old = featured_attestation(
            previous[plugin_id], f"gh:{OWNER}/{repo}", pin["version"]
        )
        if local != old:
            raise ValueError(f"{plugin_id}: local pin is not the previous or selected attestation")
        if version_key(new[0]) < version_key(old[0]):
            raise ValueError(f"{plugin_id}: selected index would downgrade {old[0]} to {new[0]}; review the pin")
        old_path, _ = pinned_source(plugin_id, pin)
        new_rev, new_hash, new_path, manifest = select_source(plugin_id, repo, *new)
        check_compatibility(plugin_id, manifest)
        pin.update(version=new[0], rev=new_rev, hash=new_hash, treeHash=new[1])
        changes[plugin_id] = (old_path, new_path)
        print(f"{plugin_id}: {old[0]} → {new[0]} ({new_rev})")
    if changes:
        refresh_dependencies(pins, changes, root=root)
    verify_dependencies(pins, retained, root=root)
    return bool(changes)


def atomic_write(path, pins):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as output:
        temp = Path(output.name)
        try:
            json.dump(pins, output, indent=2)
            output.write("\n")
            output.close()
            temp.chmod(stat.S_IMODE(path.stat().st_mode))
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true", help="verify sources and dependency pins without writing")
    mode.add_argument("--update", action="store_true", help="replace the pin file only after validation")
    parser.add_argument("--previous-aoe-rev", required=True)
    parser.add_argument("--aoe-rev", required=True)
    parser.add_argument("--pins", required=True, type=Path)
    args = parser.parse_args()
    try:
        pins = json.loads(args.pins.read_text())
        current = featured(args.aoe_rev)
        check_compatibility = _host_validator(args.aoe_rev)
        if args.check:
            verify(pins, current, root=ROOT, check_compatibility=check_compatibility)
            print("AoE plugin sources and dependency pins match the selected featured catalog")
            return 0
        previous = current if args.previous_aoe_rev == args.aoe_rev else featured(args.previous_aoe_rev)
        if refresh(pins, previous, current, root=ROOT, check_compatibility=check_compatibility):
            atomic_write(args.pins, pins)
        else:
            print("AoE plugin pins match the selected featured catalog")
        return 0
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"ERROR: AoE plugin pins: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
