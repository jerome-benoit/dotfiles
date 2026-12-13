"""Refresh fixed-output dependencies of the curated Nix AoE plugin recipes."""

import json
import os
import re
import subprocess
import tomllib


_PREFIX = "agent-of-empires."
_FREEBUF = _PREFIX + "aoe-freebuf"
_CRON = _PREFIX + "cron"
_REMINDERS = _PREFIX + "reminders"
_PYTHON = ("github", "linear")
_STATIC = {"kanban", "omp", "opencode"}
_NPM_ROOTS = {"@types/node", "typescript"}
_NPM_PACKAGES = _NPM_ROOTS | {"undici-types"}
_NPM_DEV = _NPM_ROOTS | {"@eslint/js", "eslint", "typescript-eslint", "vitest"}
_NPM_EXTRA = {"optionalDependencies", "peerDependencies", "bundleDependencies", "bundledDependencies", "workspaces"}
_WHEEL_TAGS = {
    "aarch64-darwin": "cp313-cp313-macosx_11_0_arm64",
    "x86_64-linux": "cp313-cp313-manylinux2014_x86_64.manylinux_2_17_x86_64.manylinux_2_28_x86_64",
}
_SHA256 = r"[0-9a-f]{64}"
_SRI256 = r"sha256-[A-Za-z0-9+/]{43}="
_WHEEL_ORIGIN = r"https://files\.pythonhosted\.org/packages/[0-9a-f]{2}/[0-9a-f]{2}/[0-9a-f]+/"
_PYTHON_VERSION = (3, 13)


def _require(condition, detail):
    if not condition:
        raise ValueError(detail)


def _file(path):
    _require(path.is_file() and not path.is_symlink() and path.resolve() == path.absolute(),
             f"expected a regular source file: {path.name}")
    return path.read_bytes()


def _toml(path):
    return tomllib.loads(_file(path).decode("utf-8"))


def _json(path):
    return json.loads(_file(path))


def _freebuf(source):
    manifest = _json(source / "package.json")
    lock = _json(source / "package-lock.json")
    packages = lock["packages"]
    root = packages[""]
    _require(lock["lockfileVersion"] == 3 and not (source / "npm-shrinkwrap.json").exists(),
             "expected a v3 npm package lock")
    _require(not (source / ".npmrc").exists(), "unsupported npm configuration")
    for key in ("name", "version", "bin", "devDependencies"):
        _require(root[key] == manifest[key], f"package.json and package-lock.json disagree on {key}")
    for data in (root, manifest):
        dev = data["devDependencies"]
        _require(not (data.keys() & _NPM_EXTRA) and not data.get("dependencies") and
                 _NPM_ROOTS <= dev.keys() <= _NPM_DEV, "unsupported npm root dependencies")

    pins = {}
    pending = sorted(_NPM_ROOTS)
    while pending:
        name = pending.pop()
        if name in pins:
            continue
        key = f"node_modules/{name}"
        entry = packages[key]
        _require(not (entry.keys() & _NPM_EXTRA) and entry.get("dev") is True and
                 not any(other.startswith(key + "/node_modules/") for other in packages) and
                 not any(entry.get(flag) for flag in ("link", "inBundle", "hasInstallScript", "cpu", "os", "libc")),
                 f"unsupported npm installation for {name}")
        dependencies = entry.get("dependencies", {})
        _require(dependencies.keys() <= _NPM_PACKAGES, f"unsupported npm dependency of {name}")
        pending.extend(dependencies)
        version = entry["version"]
        url = entry["resolved"]
        sha = entry["integrity"]
        archive = f"{name.rsplit('/', 1)[-1]}-{version}.tgz"
        _require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.-]+)?", version) and
                 url == f"https://registry.npmjs.org/{name}/-/{archive}" and
                 re.fullmatch(r"sha512-[A-Za-z0-9+/]{86}==", sha), f"invalid npm artifact for {name}")
        pins[name] = {"url": url, "hash": sha}
    return {name: pins[name] for name in sorted(pins)}


def _normalized(name):
    return re.sub(r"[-_.]+", "-", name).lower()


def _python_marker(marker):
    # The curated graph partitions Python minor versions, sometimes by ranges.
    matches = [
        re.fullmatch(r"python_full_version (>=|<) '([0-9]+)\.([0-9]+)'", term)
        for term in marker.split(" and ")
    ]
    _require(all(matches), f"unsupported Python marker: {marker}")
    for match in matches:
        op, major, minor = match.groups()
        if (_PYTHON_VERSION < (int(major), int(minor))) != (op == "<"):
            return False
    return True


def _in_resolution(markers):
    return not markers or any(_python_marker(marker) for marker in markers)


def _requirement(requirement):
    match = re.fullmatch(r"([A-Za-z0-9_.-]+)(\s*(?:>=|==)[0-9][A-Za-z0-9.]*)?", requirement)
    _require(match, f"unsupported Python requirement: {requirement}")
    return _normalized(match[1]), (match[2] or "").strip()


def _wheel(package, tag):
    name = package["name"]
    version = package["version"]
    _require(re.fullmatch(r"[0-9][A-Za-z0-9_.+!]*", version), f"invalid wheel version for {name}")
    prefix = f"{name.replace('-', '_')}-{version}-"
    filename = re.compile(re.escape(prefix) + tag + r"\.whl", flags=re.IGNORECASE)
    matches = [wheel for wheel in package["wheels"] if filename.fullmatch(wheel["url"].rsplit("/", 1)[-1])]
    _require(len(matches) == 1, f"expected one {tag} wheel for {name} {version}")
    wheel = matches[0]
    url, sha = wheel["url"], wheel["hash"]
    _require(re.fullmatch(_WHEEL_ORIGIN + r"[A-Za-z0-9_.+!-]+\.whl", url) and
             re.fullmatch("sha256:" + _SHA256, sha), f"invalid wheel artifact for {name}")
    return {"url": url, "hash": sha}


def _python_wheels(source, worker):
    project = _toml(source / "pyproject.toml")["project"]
    lock = _toml(source / "uv.lock")
    name = f"aoe-{worker}-plugin"
    _require(lock["version"] == 1 and lock["revision"] == 5 and
             project["name"] == name and not project.get("optional-dependencies") and
             project["scripts"][f"aoe-{worker}-worker"] == f"aoe_{worker}_plugin.main:main",
             "unsupported Python project or uv lock format")
    requires_python = project["requires-python"]
    match = re.fullmatch(r">=([0-9]+\.[0-9]+)", requires_python)
    _require(requires_python == lock["requires-python"] and match and
             _python_marker(f"python_full_version >= '{match[1]}'") and
             _in_resolution(lock.get("resolution-markers")), "uv lock does not cover Python 3.13")

    packages = lock["package"]
    roots = [package for package in packages if package["name"] == name]
    _require(len(roots) == 1 and roots[0].get("source") == {"editable": "."}, "unsupported uv workspace")
    project_lock = roots[0]
    declared = {_requirement(requirement) for requirement in project["dependencies"]}
    metadata = project_lock["metadata"]["requires-dist"]
    expected = {(dep["name"], dep.get("specifier", "")) for dep in metadata}
    _require(all(dep.keys() <= {"name", "specifier"} for dep in metadata) and declared == expected and
             {dep["name"] for dep in project_lock["dependencies"]} == {dep for dep, _ in declared},
             "pyproject.toml and uv.lock disagree on runtime requirements")

    registry = {"registry": "https://pypi.org/simple"}
    pending = list(project_lock["dependencies"])
    selected = {}
    while pending:
        edge = pending.pop()
        dep = edge["name"]
        _require(edge.keys() <= {"name", "marker", "version", "source"}, f"unsupported Python dependency: {dep}")
        if "marker" in edge and not _python_marker(edge["marker"]):
            continue
        candidates = [pkg for pkg in packages if pkg["name"] == dep and
                      ("version" not in edge or pkg.get("version") == edge["version"]) and
                      ("source" not in edge or pkg["source"] == edge["source"]) and
                      _in_resolution(pkg.get("resolution-markers"))]
        _require(len(candidates) == 1 and candidates[0]["source"] == registry and
                 not candidates[0].get("optional-dependencies"), f"unsupported uv resolution for {dep}")
        package = candidates[0]
        if dep in selected:
            _require(selected[dep] is package, f"multiple versions selected for {dep}")
            continue
        selected[dep] = package
        pending.extend(package.get("dependencies", []))

    yaml = selected.pop("pyyaml", None)
    _require((yaml is not None) == (worker == "github"), "unsupported PyYAML platform recipe")
    pure = {dep: _wheel(package, r"py3-none-any") for dep, package in selected.items()}
    platform = {system: _wheel(yaml, re.escape(tag)) for system, tag in _WHEEL_TAGS.items()} if yaml else None
    return pure, platform


def _wheel_map(wheels):
    return {_normalized(wheel["url"].rsplit("/", 1)[-1].split("-", 1)[0]): wheel for wheel in wheels}


def _python_pins(pins, updated, yaml):
    # Keep one wheel in shared only when both locks select the same artifact.
    # Reconstruct the unchanged worker's full set before recomputing the split.
    for worker in _PYTHON:
        if worker not in updated:
            updated[worker] = _wheel_map(pins["shared"] + pins[worker])
    github, linear = (updated[worker] for worker in _PYTHON)
    shared = {dep for dep in github.keys() & linear.keys() if github[dep] == linear[dep]}
    return {"shared": [github[dep] for dep in sorted(shared)], **{
        worker: [updated[worker][dep] for dep in sorted(updated[worker].keys() - shared)]
        for worker in _PYTHON
    }, "pyyaml": pins["pyyaml"] if yaml is None else yaml}


def _cargo_inputs(source):
    manifest = _toml(source / "Cargo.toml")
    _require(manifest.keys() <= {"package", "bin", "dependencies"} and
             manifest["package"]["name"] == "plugin-cron" and
             manifest["bin"] == [{"name": "plugin-cron-worker", "path": "src/main.rs"}] and
             not any((source / file).exists() for file in (".cargo/config", ".cargo/config.toml")),
             "unsupported Cargo workspace, binary or registry configuration")
    for spec in manifest["dependencies"].values():
        _require(isinstance(spec, str) or not ({"path", "git", "registry", "workspace"} & spec.keys()),
                 "unsupported Cargo dependency source")
    data = _file(source / "Cargo.lock")
    lock = tomllib.loads(data.decode("utf-8"))
    _require(lock.keys() == {"version", "package"} and lock["version"] == 4,
             "unsupported Cargo lock format")
    local = []
    for package in lock["package"]:
        if "source" in package:
            _require(package["source"] == "registry+https://github.com/rust-lang/crates.io-index" and
                     re.fullmatch(r"[A-Za-z0-9_-]+", package["name"]) and
                     re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:[+-][A-Za-z0-9.+-]+)?", package["version"]) and
                     re.fullmatch(_SHA256, package["checksum"]), "unsupported Cargo lock package source")
        else:
            local.append(package)
    _require(len(local) == 1 and local[0]["name"] == "plugin-cron" and
             local[0]["version"] == manifest["package"]["version"], "unsupported local Cargo packages")
    dependencies = manifest["dependencies"]
    names = {name if isinstance(spec, str) else spec.get("package", name) for name, spec in dependencies.items()}
    _require({ref.split(" ", 1)[0] for ref in local[0].get("dependencies", [])} == names,
             "Cargo.toml and Cargo.lock disagree on direct dependencies")
    # Staging includes the original lock bytes, even when only comments change.
    return dependencies, lock, data


def _cargo_hash(source, root):
    lock = json.loads((root / "flake.lock").read_bytes())
    nodes = lock["nodes"]
    locked = nodes[nodes[lock["root"]]["inputs"]["nixpkgs"]]["locked"]
    _require(locked["type"] == "github" and locked["owner"].lower() == "nixos" and locked["repo"] == "nixpkgs" and
             re.fullmatch(r"[0-9a-f]{40}", locked["rev"]) and re.fullmatch(_SRI256, locked["narHash"]),
             "unsupported locked nixpkgs input")
    nixpkgs = {key: locked[key] for key in ("type", "owner", "repo", "rev", "narHash")}
    # Evaluate only the fixed-output staging derivation from our pinned nixpkgs.
    # It reads Cargo.lock and downloads registry archives, without building code.
    proc = subprocess.run(
        ["nix", "build", "--impure", "--no-link", "--expr", '''
          let
            nixpkgs = builtins.fetchTree (builtins.fromJSON (builtins.getEnv "AOE_PLUGIN_NIXPKGS"));
            pkgs = import nixpkgs.outPath { system = builtins.currentSystem; };
          in (pkgs.rustPlatform.fetchCargoVendor {
            name = "plugin-cron-worker";
            src = builtins.storePath (builtins.getEnv "AOE_PLUGIN_CRON_SOURCE");
            hash = pkgs.lib.fakeHash;
          }).vendorStaging
        '''],
        env=dict(os.environ, AOE_PLUGIN_NIXPKGS=json.dumps(nixpkgs), AOE_PLUGIN_CRON_SOURCE=str(source)),
        text=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=600,
    )
    mismatch = re.findall(
        r"hash mismatch in fixed-output derivation '[^'\n]*/[^/'\n]+-plugin-cron-worker-vendor-staging\.drv':\s*"
        r"specified:\s*sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\s*got:\s*(" + _SRI256 + r")",
        proc.stderr,
    )
    _require(proc.returncode != 0 and len(mismatch) == 1 and
             len(re.findall(r"got:\s*" + _SRI256, proc.stderr)) == 1,
             f"cannot determine Cron Cargo hash from pinned Nix vendor staging:\n{proc.stderr.rstrip()}")
    return mismatch[0]


def _reminders_contract(source):
    # Upstream uses an external executable from PATH and has no binary lock.
    # Keep our independent pin only across updates that leave its consumers,
    # launcher, and dependency declarations unchanged.
    files = [source / "scripts/write_worker_launcher.py"]
    files.extend(path for path in (source / "src").rglob("*") if not path.is_dir() or path.is_symlink())
    for file in ("pyproject.toml", "requirements.txt", "uv.lock", "setup.py", "setup.cfg"):
        path = source / file
        if path.exists() or path.is_symlink():
            files.append(path)
    readme = _file(source / "README.md")
    return ({path.relative_to(source): _file(path) for path in files},
            [line for line in readme.splitlines() if b"remindctl" in line.lower()])


def refresh_dependencies(pins, changes, *, root, verify=False):
    """Apply dependency pins for changed, verified source trees, or raise ValueError."""
    updates = {}
    python = {}
    yaml = None
    cargo = None
    for plugin, (old, new) in sorted(changes.items()):
        try:
            _require(plugin.startswith(_PREFIX), "unsupported plugin namespace")
            _require(_toml(old / "aoe-plugin.toml").get("runtime") == _toml(new / "aoe-plugin.toml").get("runtime"),
                     "runtime recipe changed; review Nix packaging")
            worker = plugin.removeprefix(_PREFIX)
            if plugin == _FREEBUF:
                for script in ("scripts/build.mjs", "scripts/write-aoe-wrapper.mjs"):
                    _require(_file(old / script) == _file(new / script),
                             f"{script} changed; review Nix packaging")
                updates["freebufBuildDependencies"] = _freebuf(new)
            elif plugin == _CRON:
                if verify:
                    _cargo_inputs(new)
                    cargo = new
                else:
                    old_deps, old_lock, old_data = _cargo_inputs(old)
                    new_deps, new_lock, new_data = _cargo_inputs(new)
                    _require(old_deps == new_deps or old_lock != new_lock,
                             "Cargo.toml dependencies changed without updating Cargo.lock")
                    if old_data != new_data:
                        cargo = new
            elif worker in _PYTHON:
                python[worker], platforms = _python_wheels(new, worker)
                if platforms is not None:
                    yaml = platforms
            elif plugin == _REMINDERS:
                _require(_reminders_contract(old) == _reminders_contract(new),
                         "Reminders runtime inputs changed; review the independent remindctl pin")
            else:
                _require(worker in _STATIC, "no dependency recipe for plugin")
        except (AttributeError, KeyError, OSError, TypeError, ValueError) as error:
            raise ValueError(f"{plugin}: {error}") from error
    if python:
        updates["pythonWheels"] = _python_pins(pins["pythonWheels"], python, yaml)
    if cargo is not None:
        try:
            pins["plugins"][_CRON]["cargoHash"] = _cargo_hash(cargo, root)
        except (AttributeError, KeyError, OSError, TypeError, ValueError) as error:
            raise ValueError(f"{_CRON}: {error}") from error
    pins.update(updates)
