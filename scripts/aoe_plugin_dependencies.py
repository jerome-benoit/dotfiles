"""Refresh fixed-output dependencies of the curated Nix AoE plugin recipes."""

import json
import os
import re
import subprocess
import tomllib

from packaging.requirements import Requirement
from packaging.specifiers import SpecifierSet
from packaging.version import Version


_PREFIX = "agent-of-empires."
_FREEBUF = _PREFIX + "aoe-freebuf"
_CRON = _PREFIX + "cron"
_DESKS = _PREFIX + "desks"
_REMINDERS = _PREFIX + "reminders"
_PYTHON_PACKAGING_FILES = ("pyproject.toml", "requirements.txt", "uv.lock", "setup.py", "setup.cfg")
_PYTHON = ("github", "linear")
_MANIFEST_ONLY = {"grok", "omp", "opencode", "pi", "prime-agent"}
_NPM_ROOTS = {"@types/node", "typescript"}
_NPM_PACKAGES = _NPM_ROOTS | {"undici-types"}
_NPM_DEV = _NPM_ROOTS | {"@eslint/js", "eslint", "typescript-eslint", "vitest"}
_NPM_EXTRA = {"optionalDependencies", "peerDependencies", "bundleDependencies", "bundledDependencies", "workspaces"}
_NPM_INSTALL_HOOKS = {"preinstall", "install", "postinstall", "prepublish", "preprepare",
                      "prepare", "postprepare", "dependencies"}
_NPM_NUMBER = r"(?:0|[1-9][0-9]{0,14})"
_NPM_PRERELEASE = r"(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)"
_NPM_VERSION = re.compile(
    rf"({_NPM_NUMBER})\.({_NPM_NUMBER})\.({_NPM_NUMBER})(-"
    rf"{_NPM_PRERELEASE}(?:\.{_NPM_PRERELEASE})*)?"
)
_NPM_RANGE = re.compile(rf"([~^])({_NPM_NUMBER})(?:\.({_NPM_NUMBER})(?:\.({_NPM_NUMBER}))?)?")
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


def _is_regular_source_file(path):
    return path.is_file() and not path.is_symlink() and path.resolve() == path.absolute()


def _file(path):
    _require(_is_regular_source_file(path), f"expected a regular source file: {path.name}")
    return path.read_bytes()


def _toml(path):
    return tomllib.loads(_file(path).decode("utf-8"))


def _json(path):
    return json.loads(_file(path))


def _npm_satisfies(version, constraint):
    # Curated npm subset: exact SemVer without build metadata, or one
    # caret/tilde range with stable numeric bounds. Reject all other forms.
    if _NPM_VERSION.fullmatch(constraint):
        return version[0] == constraint
    bound = _NPM_RANGE.fullmatch(constraint)
    _require(bound, f"unsupported npm version constraint: {constraint!r}")
    operator, major, minor, patch = bound.groups()
    lower = (int(major), int(minor or 0), int(patch or 0))
    if minor is None or (operator == "^" and lower[0]):
        prefix = 1
    elif operator == "~" or patch is None or lower[1]:
        prefix = 2
    else:
        prefix = 3
    actual = tuple(map(int, version.group(1, 2, 3)))
    return not version[4] and actual >= lower and actual[:prefix] == lower[:prefix]


def _freebuf(source):
    manifest = _json(source / "package.json")
    lock = _json(source / "package-lock.json")
    packages = lock["packages"]
    root = packages[""]
    _require(lock["lockfileVersion"] == 3 and not (source / "npm-shrinkwrap.json").exists(),
             "expected a v3 npm package lock")
    _require(not (source / ".npmrc").exists(), "unsupported npm configuration")
    hooks = manifest.get("scripts", {}).keys() & _NPM_INSTALL_HOOKS
    _require(not hooks, f"unsupported npm install hooks: {', '.join(sorted(hooks))}")
    for key in ("name", "version", "bin", "devDependencies"):
        _require(root[key] == manifest[key], f"package.json and package-lock.json disagree on {key}")
    for data in (root, manifest):
        dev = data["devDependencies"]
        _require(not (data.keys() & _NPM_EXTRA) and not data.get("dependencies") and
                 _NPM_ROOTS <= dev.keys() <= _NPM_DEV, "unsupported npm root dependencies")

    pins = {}
    pending = [("root", name, root["devDependencies"][name]) for name in sorted(_NPM_ROOTS)]
    while pending:
        parent, name, constraint = pending.pop()
        key = f"node_modules/{name}"
        entry = packages[key]
        version = entry["version"]
        parsed = _NPM_VERSION.fullmatch(version) if len(version) <= 256 else None
        _require(parsed, f"invalid npm artifact for {name}")
        _require(_npm_satisfies(parsed, constraint),
                 f"npm dependency {parent} -> {name}: locked version {version} does not satisfy {constraint!r}")
        if name in pins:
            continue
        _require(not (entry.keys() & _NPM_EXTRA) and entry.get("dev") is True and
                 not any(other.startswith(key + "/node_modules/") for other in packages) and
                 not any(entry.get(flag) for flag in ("link", "inBundle", "hasInstallScript", "cpu", "os", "libc")),
                 f"unsupported npm installation for {name}")
        dependencies = entry.get("dependencies", {})
        _require(dependencies.keys() <= _NPM_PACKAGES, f"unsupported npm dependency of {name}")
        pending.extend((name, dep, specifier) for dep, specifier in dependencies.items())
        url = entry["resolved"]
        sha = entry["integrity"]
        archive = f"{name.rsplit('/', 1)[-1]}-{version}.tgz"
        _require(url == f"https://registry.npmjs.org/{name}/-/{archive}" and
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


def _requirement(raw):
    requirement = Requirement(raw)
    _require(not (requirement.extras or requirement.marker or requirement.url),
             f"unsupported Python requirement: {raw}")
    return _normalized(requirement.name), requirement.specifier


def _python_candidates(edge, packages):
    return (pkg for pkg in packages if pkg["name"] == edge["name"] and
            ("version" not in edge or pkg.get("version") == edge["version"]) and
            ("source" not in edge or pkg["source"] == edge["source"]))


def _check_python_requirements(declared, edges, packages, registry):
    requirements = {}
    for dep, specifier in declared:
        requirements[dep] = requirements[dep] & specifier if dep in requirements else specifier

    # Direct requirements are unconditional. Validate possible targets even
    # outside the Python 3.13 slice, where their wheels will not be projected.
    active = set()
    for edge in edges:
        dep = edge["name"]
        _require(edge.keys() <= {"name", "marker", "version", "source"}, f"unsupported Python dependency: {dep}")
        if "marker" not in edge or _python_marker(edge["marker"]):
            active.add(dep)
        candidates = list(_python_candidates(edge, packages))
        _require(candidates, f"unsupported uv resolution for {dep}")
        specifier = requirements[dep]
        for package in candidates:
            _require(package["source"] == registry, f"unsupported uv resolution for {dep}")
            version = package["version"]
            Version(version)
            # uv already chose the release; test the specifier, not the
            # resolver's preference for final releases over prereleases.
            _require(specifier.contains(version, prereleases=True),
                     f"Python dependency {dep}: locked version {version} does not satisfy {str(specifier)!r}")
    _require(active == requirements.keys(), "uv lock does not resolve every direct requirement for Python 3.13")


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


def _check_python_worker_layout(source, worker):
    # The Nix wrapper sets PYTHONPATH to src and runs this module directly.
    entry = f"src/aoe_{worker}_plugin/main.py"
    _require(_is_regular_source_file(source / entry), f"Nix worker requires a regular source file: {entry}")


def _check_desks_layout(source):
    # Desks is stdlib-only Python and runs both entry points directly from $out.
    for entry in (
        "scripts/write_worker_launcher.py",
        "desks/__main__.py",
        "desk_core/worker.py",
        "desk_terminal/__main__.py",
    ):
        _require(_is_regular_source_file(source / entry), f"Nix Desks package requires a regular source file: {entry}")
    for file in _PYTHON_PACKAGING_FILES:
        path = source / file
        _require(not path.exists() and not path.is_symlink(), f"Desks added Python packaging file {file}; review Nix packaging")


def _python_wheels(source, worker):
    _check_python_worker_layout(source, worker)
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
    expected = {(dep["name"], SpecifierSet(dep.get("specifier", ""))) for dep in metadata}
    _require(all(dep.keys() <= {"name", "specifier"} for dep in metadata) and declared == expected and
             {dep["name"] for dep in project_lock["dependencies"]} == {dep for dep, _ in declared},
             "pyproject.toml and uv.lock disagree on runtime requirements")

    registry = {"registry": "https://pypi.org/simple"}
    _check_python_requirements(declared, project_lock["dependencies"], packages, registry)
    pending = list(project_lock["dependencies"])
    selected = {}
    while pending:
        edge = pending.pop()
        dep = edge["name"]
        _require(edge.keys() <= {"name", "marker", "version", "source"}, f"unsupported Python dependency: {dep}")
        if "marker" in edge and not _python_marker(edge["marker"]):
            continue
        candidates = [pkg for pkg in _python_candidates(edge, packages) if _in_resolution(pkg.get("resolution-markers"))]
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


def check_lock_pins(pins, sources):
    """Check dependency pins and Python worker layouts for the supplied plugin sources."""
    python = {}
    yaml = None
    for plugin in (_FREEBUF, _DESKS, *(_PREFIX + worker for worker in _PYTHON), _REMINDERS):
        if plugin not in sources:
            continue
        try:
            if plugin == _FREEBUF:
                _require(_freebuf(sources[plugin]) == pins["freebufBuildDependencies"],
                         "npm dependency pins do not match package-lock.json")
            elif plugin == _DESKS:
                _check_desks_layout(sources[plugin])
            elif plugin == _REMINDERS:
                _check_python_worker_layout(sources[plugin], "reminders")
            else:
                worker = plugin.removeprefix(_PREFIX)
                python[worker], platforms = _python_wheels(sources[plugin], worker)
                if platforms is not None:
                    yaml = platforms
        except (AttributeError, KeyError, OSError, TypeError, ValueError) as error:
            raise ValueError(f"{plugin}: {error}") from error
    if python:
        try:
            wheels = pins["pythonWheels"]
            _require(_python_pins(wheels, python, yaml) == wheels, "wheel pins do not match uv.lock")
        except (AttributeError, KeyError, OSError, TypeError, ValueError) as error:
            raise ValueError(f"pythonWheels: {error}") from error


def _cargo_inputs(source):
    manifest = _toml(source / "Cargo.toml")
    _require(manifest.keys() <= {"package", "bin", "dependencies"} and
             manifest["package"]["name"] == "plugin-cron" and "workspace" not in manifest["package"] and
             manifest["bin"] == [{"name": "plugin-cron-worker", "path": "src/main.rs"}] and
             not any((source / file).exists() for file in (".cargo/config", ".cargo/config.toml")),
             "unsupported Cargo workspace, binary or registry configuration")
    for spec in manifest.get("dependencies", {}).values():
        _require(isinstance(spec, str) or
                 not ({"path", "git", "registry", "registry-index", "registry_index", "workspace"} & spec.keys()),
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
    # Staging includes the original lock bytes, even when only comments change.
    return data


def _cargo_env(source, root, version):
    lock = json.loads((root / "flake.lock").read_bytes())
    nodes = lock["nodes"]
    locked = nodes[nodes[lock["root"]]["inputs"]["nixpkgs"]]["locked"]
    _require(locked["type"] == "github" and locked["owner"].lower() == "nixos" and locked["repo"] == "nixpkgs" and
             re.fullmatch(r"[0-9a-f]{40}", locked["rev"]) and re.fullmatch(_SRI256, locked["narHash"]),
             "unsupported locked nixpkgs input")
    nixpkgs = {key: locked[key] for key in ("type", "owner", "repo", "rev", "narHash")}
    return dict(os.environ, AOE_PLUGIN_NIXPKGS=json.dumps(nixpkgs), AOE_PLUGIN_CRON_SOURCE=str(source),
                AOE_PLUGIN_CRON_NAME=f"plugin-cron-worker-{version}")


def _cargo_build(env, target, *, cargo_hash=""):
    return subprocess.run(
        ["nix", "build", "--impure", "--no-link", "--expr", """
          let
            nixpkgs = builtins.fetchTree (builtins.fromJSON (builtins.getEnv "AOE_PLUGIN_NIXPKGS"));
            pkgs = import nixpkgs.outPath { system = builtins.currentSystem; };
            name = builtins.getEnv "AOE_PLUGIN_CRON_NAME";
            src = builtins.storePath (builtins.getEnv "AOE_PLUGIN_CRON_SOURCE");
            hash = builtins.getEnv "AOE_PLUGIN_CRON_HASH";
            vendor = pkgs.rustPlatform.fetchCargoVendor {
              inherit name src;
              hash = if hash == "" then pkgs.lib.fakeHash else hash;
            };
          in {
            staging = vendor.vendorStaging;
            # Resolve the full graph without compiling or executing any plugin code.
            check = pkgs.runCommand "plugin-cron-lock-check" {
              nativeBuildInputs = [ pkgs.cargo pkgs.rustc ];
            } ''
              export CARGO_HOME="$TMPDIR/cargo"
              mkdir -p "$CARGO_HOME"
              cmp "${src}/Cargo.lock" "${vendor}/Cargo.lock"
              substitute "${vendor}/.cargo/config.toml" "$CARGO_HOME/config.toml" \\
                --subst-var-by vendor "${vendor}"
              cargo metadata --format-version 1 --locked --offline \\
                --manifest-path "${src}/Cargo.toml" > /dev/null
              touch "$out"
            '';
          }
        """, target],
        env=dict(env, AOE_PLUGIN_CRON_HASH=cargo_hash),
        text=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=600,
    )


def _cargo_hash(env):
    # The staging derivation reads Cargo.lock and downloads registry archives.
    proc = _cargo_build(env, "staging")
    staging = re.escape(env["AOE_PLUGIN_CRON_NAME"] + "-vendor-staging.drv")
    mismatch = re.findall(
        r"hash mismatch in fixed-output derivation '[^'\n]*/[^/'\n]+-" + staging + r"':\s*"
        r"specified:\s*sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\s*got:\s*(" + _SRI256 + r")",
        proc.stderr,
    )
    _require(proc.returncode != 0 and len(mismatch) == 1 and
             len(re.findall(r"got:\s*" + _SRI256, proc.stderr)) == 1,
             f"cannot determine Cron Cargo hash from pinned Nix vendor staging:\n{proc.stderr.rstrip()}")
    return mismatch[0]


def _verify_remindctl(pin):
    _require(pin is not None and pin.keys() == {"url", "hash"},
             "missing or malformed independent remindctl pin")
    _require(re.fullmatch(
        r"https://github\.com/openclaw/remindctl/releases/download/v[0-9]+\.[0-9]+\.[0-9]+/remindctl-macos\.zip",
        pin["url"],
    ) and re.fullmatch(r"sha256:" + _SHA256 + "|" + _SRI256, pin["hash"]),
             "invalid independent remindctl archive URL or hash")
    subprocess.run(
        ["nix", "store", "prefetch-file", "--expected-hash", pin["hash"], pin["url"]],
        check=True, stdout=subprocess.DEVNULL, timeout=300,
    )


def _reminders_contract(source):
    # Upstream uses an external executable from PATH and has no binary lock.
    # Keep our independent pin only across updates that leave its consumers,
    # launcher, and dependency declarations unchanged.
    files = [source / "scripts/write_worker_launcher.py"]
    files.extend(path for path in (source / "src").rglob("*") if not path.is_dir() or path.is_symlink())
    for file in _PYTHON_PACKAGING_FILES:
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
            runtime = _toml(new / "aoe-plugin.toml").get("runtime")
            _require(_toml(old / "aoe-plugin.toml").get("runtime") == runtime,
                     "runtime recipe changed; review Nix packaging")
            worker = plugin.removeprefix(_PREFIX)
            if plugin == _FREEBUF:
                for script in ("scripts/build.mjs", "scripts/write-aoe-wrapper.mjs"):
                    _require(_file(old / script) == _file(new / script),
                             f"{script} changed; review Nix packaging")
                updates["freebufBuildDependencies"] = _freebuf(new)
            elif plugin == _CRON:
                data = _cargo_inputs(new)
                cargo = (new, not verify and _file(old / "Cargo.lock") != data)
            elif plugin == _DESKS:
                _check_desks_layout(new)
                _require(_file(old / "scripts/write_worker_launcher.py") == _file(new / "scripts/write_worker_launcher.py"),
                         "scripts/write_worker_launcher.py changed; review Nix packaging")
            elif worker in _PYTHON:
                python[worker], platforms = _python_wheels(new, worker)
                if platforms is not None:
                    yaml = platforms
            elif plugin == _REMINDERS:
                _check_python_worker_layout(new, worker)
                _require(_reminders_contract(old) == _reminders_contract(new),
                         "Reminders runtime inputs changed; review the independent remindctl pin")
                _verify_remindctl(pins.get("remindctl"))
            elif worker in _MANIFEST_ONLY:
                _require(runtime is None, "manifest-only plugin declares a runtime; review Nix packaging")
            else:
                _require(worker == "kanban", "no dependency recipe for plugin")
        except (AttributeError, KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
            raise ValueError(f"{plugin}: {error}") from error
    if python:
        updates["pythonWheels"] = _python_pins(pins["pythonWheels"], python, yaml)
    if cargo is not None:
        try:
            source, rehash = cargo
            pin = pins["plugins"][_CRON]
            env = _cargo_env(source, root, pin["version"])
            cargo_hash = _cargo_hash(env) if rehash else pin["cargoHash"]
            _require(re.fullmatch(_SRI256, cargo_hash), "invalid Cron Cargo hash")
            proc = _cargo_build(env, "check", cargo_hash=cargo_hash)
            _require(proc.returncode == 0,
                     f"Cargo.toml does not resolve under the locked Cron vendor:\n{proc.stderr.rstrip()}")
            if rehash:
                pin["cargoHash"] = cargo_hash
        except (AttributeError, KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
            raise ValueError(f"{_CRON}: {error}") from error
    pins.update(updates)
