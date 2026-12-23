from copy import deepcopy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from aoe_plugin_dependencies import check_lock_pins, refresh_dependencies


_PREFIX = "agent-of-empires."
_PYTHONHOST = "https://files.pythonhosted.org/packages/aa/bb/abcd/"
_CARGO_MANIFEST = '''
[package]
name = "plugin-cron"
version = "1.0.0"
[[bin]]
name = "plugin-cron-worker"
path = "src/main.rs"
[dependencies]
serde = "1"
'''
_CARGO_HASH = "sha256-" + "B" * 42 + "A="
_CARGO_NEXT_HASH = "sha256-" + "C" * 42 + "A="
_CARGO_LOCK = f'''
version = 4
[[package]]
name = "plugin-cron"
version = "1.0.0"
dependencies = ["serde"]
[[package]]
name = "serde"
version = "1.0.1"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "{'a' * 64}"
'''


def _cargo_probe_result():
    return subprocess.CompletedProcess(["nix"], 1, stderr=(
        "error: hash mismatch in fixed-output derivation '/nix/store/xyz-plugin-cron-worker-1.0.0-vendor-staging.drv':\n"
        f"         specified: sha256-{'A' * 43}=\n"
        f"            got:    {_CARGO_NEXT_HASH}\n"
    ))


def _wheel(name, version, tag="py3-none-any"):
    return {"url": f"{_PYTHONHOST}{name}-{version}-{tag}.whl", "hash": "sha256:" + "a" * 64}


def _uv_package(name, version, tags=("py3-none-any",)):
    wheels = ", ".join(
        '{ url = "' + wheel["url"] + '", hash = "' + wheel["hash"] + '" }'
        for wheel in (_wheel(name, version, tag) for tag in tags)
    )
    return f'''
[[package]]
name = "{name}"
version = "{version}"
source = {{ registry = "https://pypi.org/simple" }}
wheels = [{wheels}]
'''


def _write_python_worker(source, worker, code="raise RuntimeError('worker module must not execute')\n"):
    entry = source / f"src/aoe_{worker}_plugin/main.py"
    entry.parent.mkdir(parents=True)
    entry.write_text(code)
    return entry


class DependencyRefreshTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.old = self.root / "old"
        self.new = self.root / "new"
        for source in (self.old, self.new):
            source.mkdir()
            (source / "aoe-plugin.toml").write_text('[runtime]\ncommand = ["worker"]\n')
        self.pins = {"plugins": {}}

    def refresh(self, plugin, *, verify=False):
        refresh_dependencies(self.pins, {_PREFIX + plugin: (self.old, self.new)}, root=self.root, verify=verify)

    def assert_rejects_moved_python_worker(self, worker, entry):
        plugin = _PREFIX + worker
        sources = {plugin: self.new}
        check_lock_pins(self.pins, sources)
        before = deepcopy(self.pins)
        moved = entry.with_name("worker.py")
        entry.rename(moved)
        try:
            error = rf"{plugin}: Nix worker requires a regular source file: src/aoe_{worker}_plugin/main\.py"
            with self.assertRaisesRegex(ValueError, error):
                check_lock_pins(self.pins, sources)
            with self.assertRaisesRegex(ValueError, error):
                self.refresh(worker)
            self.assertEqual(self.pins, before)
        finally:
            moved.rename(entry)

    def set_up_cron(self):
        for source in (self.old, self.new):
            (source / "Cargo.toml").write_text(_CARGO_MANIFEST)
            (source / "Cargo.lock").write_text(_CARGO_LOCK)
        self.pins["plugins"][_PREFIX + "cron"] = {"version": "1.0.0", "cargoHash": _CARGO_HASH}
        (self.root / "flake.lock").write_text(json.dumps({
            "root": "root",
            "nodes": {
                "root": {"inputs": {"nixpkgs": "nixpkgs"}},
                "nixpkgs": {"locked": {
                    "type": "github", "owner": "nixos", "repo": "nixpkgs", "rev": "b" * 40,
                    "narHash": "sha256-" + "A" * 43 + "=",
                }},
            },
        }))

    def test_freebuf_updates_compiler_and_transitive_pins(self):
        for source in (self.old, self.new):
            (source / "scripts").mkdir()
            (source / "scripts/build.mjs").write_text("// build\n")
            (source / "scripts/write-aoe-wrapper.mjs").write_text("// launcher\n")
        root = {"name": "aoe-freebuf", "version": "0.1.3", "bin": {"worker": "dist/main.js"},
                "devDependencies": {"@types/node": "22.1.0", "typescript": "^5", "eslint": "^9"}}
        packages = {"": root}
        dependencies = {"@types/node": "22.1.0", "typescript": "5.1.0", "undici-types": "6.2.0"}
        for name, version in dependencies.items():
            packages[f"node_modules/{name}"] = {
                "version": version, "dev": True, "integrity": "sha512-" + "A" * 86 + "==",
                "resolved": f"https://registry.npmjs.org/{name}/-/{name.rsplit('/', 1)[-1]}-{version}.tgz",
            }
        packages["node_modules/@types/node"]["dependencies"] = {"undici-types": "~6.2.0"}
        (self.new / "package.json").write_text(json.dumps(root))
        lock = self.new / "package-lock.json"
        lock.write_text(json.dumps({"lockfileVersion": 3, "packages": packages}))
        self.pins["freebufBuildDependencies"] = {"undici-types": {"hash": "stale"}}

        self.refresh("aoe-freebuf")
        pins = self.pins["freebufBuildDependencies"]
        self.assertEqual(pins["typescript"]["url"], packages["node_modules/typescript"]["resolved"])
        self.assertEqual(pins["undici-types"]["hash"], packages["node_modules/undici-types"]["integrity"])

        offline_sources = {_PREFIX + "aoe-freebuf": self.new, _PREFIX + "cron": self.root / "unavailable"}
        check_lock_pins(self.pins, offline_sources)
        before = deepcopy(self.pins)
        for hook in ("postinstall", "prepare"):
            with self.subTest(hook=hook):
                (self.new / "package.json").write_text(json.dumps({**root, "scripts": {hook: "node generate.mjs"}}))
                with self.assertRaisesRegex(ValueError, f"unsupported npm install hooks: {hook}"):
                    check_lock_pins(self.pins, offline_sources)
                with self.assertRaisesRegex(ValueError, f"unsupported npm install hooks: {hook}"):
                    self.refresh("aoe-freebuf")
                self.assertEqual(self.pins, before)
        (self.new / "package.json").write_text(json.dumps(root))
        for parent, dep, spec in (("root", "typescript", "^5.2"), ("@types/node", "undici-types", "~6.1.0"),
                                  ("@types/node", "typescript", "5.2.0")):
            with self.subTest(parent=parent, dependency=dep, constraint=spec):
                constraints = (root["devDependencies"] if parent == "root" else
                               packages[f"node_modules/{parent}"]["dependencies"])
                previous = constraints.get(dep)
                constraints[dep] = spec
                (self.new / "package.json").write_text(json.dumps(root))
                lock.write_text(json.dumps({"lockfileVersion": 3, "packages": packages}))
                with self.assertRaisesRegex(ValueError, f"npm dependency {parent} -> {dep}:.*does not satisfy"):
                    check_lock_pins(self.pins, offline_sources)
                if previous is None:
                    del constraints[dep]
                else:
                    constraints[dep] = previous
        (self.new / "package.json").write_text(json.dumps(root))

        packages["node_modules/undici-types"]["integrity"] = "sha512-" + "B" * 86 + "=="
        lock.write_text(json.dumps({"lockfileVersion": 3, "packages": packages}))
        with self.assertRaisesRegex(ValueError, "npm dependency pins do not match package-lock.json"):
            check_lock_pins(self.pins, offline_sources)
        self.assertEqual(self.pins, before)

        packages["node_modules/@types/node/node_modules/undici-types"] = packages["node_modules/undici-types"]
        lock.write_text(json.dumps({"lockfileVersion": 3, "packages": packages}))
        with self.assertRaisesRegex(ValueError, "unsupported npm installation for @types/node"):
            self.refresh("aoe-freebuf")

    def test_python_repartitions_shared_wheels_and_selects_cpython_313(self):
        entry = _write_python_worker(self.new, "linear")
        (self.new / "pyproject.toml").write_text('''
[project]
name = "aoe-linear-plugin"
requires-python = ">=3.10"
dependencies = ["httpx>=0.27"]
[project.scripts]
aoe-linear-worker = "aoe_linear_plugin.main:main"
''')
        lock = '''
version = 1
revision = 5
requires-python = ">=3.10"
resolution-markers = ["python_full_version >= '3.15'", "python_full_version >= '3.11' and python_full_version < '3.15'", "python_full_version < '3.11'"]
[[package]]
name = "aoe-linear-plugin"
source = { editable = "." }
dependencies = [{ name = "httpx" }]
[package.metadata]
requires-dist = [{ name = "httpx", specifier = ">=0.27" }]
'''
        lock += _uv_package("httpx", "0.29.0") + '''
dependencies = [
    { name = "anyio" },
    { name = "oldcompat", marker = "python_full_version < '3.13'" },
    { name = "newcompat", marker = "python_full_version >= '3.13'" },
]
'''
        lock += _uv_package("anyio", "4.1.0") + _uv_package("newcompat", "1.0.0")
        (self.new / "uv.lock").write_text(lock)
        self.pins["pythonWheels"] = {
            "shared": [_wheel("httpx", "0.28.1")],
            "github": [_wheel("anyio", "4.1.0")],
            "linear": [_wheel("anyio", "4.0.0")],
            "pyyaml": {"x86_64-linux": _wheel("pyyaml", "6.0.3", "cp313-cp313-manylinux2014_x86_64")},
        }
        self.refresh("linear")
        wheels = self.pins["pythonWheels"]
        self.assertEqual(wheels["shared"], [_wheel("anyio", "4.1.0")])
        self.assertEqual(wheels["github"], [_wheel("httpx", "0.28.1")])
        self.assertEqual(wheels["linear"], [_wheel("httpx", "0.29.0"), _wheel("newcompat", "1.0.0")])

        self.assert_rejects_moved_python_worker("linear", entry)
        offline_sources = {_PREFIX + "linear": self.new}
        before = deepcopy(self.pins)
        (self.new / "uv.lock").write_text(lock.replace("newcompat-1.0.0", "newcompat-1.0.1")
                                           .replace('version = "1.0.0"', 'version = "1.0.1"'))
        with self.assertRaisesRegex(ValueError, "wheel pins do not match uv.lock"):
            check_lock_pins(self.pins, offline_sources)
        self.assertEqual(self.pins, before)

        (self.new / "uv.lock").write_text(lock.replace('specifier = ">=0.27"', 'specifier = ">=0.26"'))
        with self.assertRaisesRegex(ValueError, "disagree on runtime requirements"):
            self.refresh("linear")
        self.assertEqual(self.pins["pythonWheels"]["linear"], wheels["linear"])

    def test_python_checks_direct_constraints_even_on_inactive_lock_edges(self):
        _write_python_worker(self.new, "linear")
        manifest_path = self.new / "pyproject.toml"
        lock_path = self.new / "uv.lock"
        self.pins["pythonWheels"] = {"shared": [], "github": [], "linear": [], "pyyaml": {}}
        for spec, active, inactive, invalid in (
            (">=0.29", "0.29.0", "0.30.0", None),
            ("==0.29", "0.29.0", "0.29", None),
            (">=0.30", "0.29.0", "0.30.1", "0.29.0"),
            ("==0.30", "0.30.0", "0.29.0", "0.29.0"),
        ):
            with self.subTest(specifier=spec, active=active, inactive=inactive):
                manifest_path.write_text(f'''
[project]
name = "aoe-linear-plugin"
requires-python = ">=3.10"
dependencies = ["httpx{spec}"]
[project.scripts]
aoe-linear-worker = "aoe_linear_plugin.main:main"
''')
                lock_path.write_text(f'''
version = 1
revision = 5
requires-python = ">=3.10"
[[package]]
name = "aoe-linear-plugin"
source = {{ editable = "." }}
dependencies = [
    {{ name = "httpx", version = "{active}", marker = "python_full_version >= '3.13'" }},
    {{ name = "httpx", version = "{inactive}", marker = "python_full_version < '3.13'" }},
]
[package.metadata]
requires-dist = [{{ name = "httpx", specifier = "{spec}" }}]
''' + _uv_package("httpx", active) + _uv_package("httpx", inactive))
                if invalid is None:
                    self.refresh("linear")
                    self.assertEqual(self.pins["pythonWheels"]["linear"], [_wheel("httpx", active)])
                else:
                    before = deepcopy(self.pins)
                    with self.assertRaisesRegex(ValueError, "Python dependency httpx:.*does not satisfy") as error:
                        self.refresh("linear")
                    self.assertIn(f"locked version {invalid} ", str(error.exception))
                    self.assertEqual(self.pins, before)

    def test_github_selects_only_curated_platform_wheels(self):
        entry = _write_python_worker(self.new, "github")
        (self.new / "pyproject.toml").write_text('''
[project]
name = "aoe-github-plugin"
requires-python = ">=3.10"
dependencies = ["PyYAML>=6.0.2"]
[project.scripts]
aoe-github-worker = "aoe_github_plugin.main:main"
''')
        darwin = "cp313-cp313-macosx_11_0_arm64"
        linux = "cp313-cp313-manylinux2014_x86_64.manylinux_2_17_x86_64.manylinux_2_28_x86_64"
        lock = '''
version = 1
revision = 5
requires-python = ">=3.10"
[[package]]
name = "aoe-github-plugin"
source = { editable = "." }
dependencies = [{ name = "pyyaml" }]
[package.metadata]
requires-dist = [{ name = "pyyaml", specifier = ">=6.0.2" }]
'''
        alternatives = ("cp313t-cp313t-macosx_11_0_arm64", "cp314-cp314-macosx_11_0_arm64")
        lock_path = self.new / "uv.lock"
        lock_path.write_text(lock + _uv_package("pyyaml", "6.0.4", (*alternatives, darwin, linux)))
        self.pins["pythonWheels"] = {
            "shared": [],
            "github": [],
            "linear": [],
            "pyyaml": {"aarch64-darwin": _wheel("pyyaml", "6.0.3", darwin)},
        }
        self.refresh("github")
        self.assertEqual(self.pins["pythonWheels"]["pyyaml"], {
            "aarch64-darwin": _wheel("pyyaml", "6.0.4", darwin),
            "x86_64-linux": _wheel("pyyaml", "6.0.4", linux),
        })

        self.assert_rejects_moved_python_worker("github", entry)
        lock_path.write_text(lock + _uv_package("pyyaml", "6.0.4", (*alternatives, linux)))
        with self.assertRaisesRegex(ValueError, "expected one cp313"):
            self.refresh("github")

    def test_cron_resolves_manifest_only_changes_without_rehashing(self):
        self.set_up_cron()
        manifest = self.new / "Cargo.toml"
        manifest.write_text(_CARGO_MANIFEST.replace('serde = "1"', 'serde = "=1.0.1"'))
        with patch("aoe_plugin_dependencies.subprocess.run",
                   return_value=subprocess.CompletedProcess(["nix"], 0, stderr="")):
            self.refresh("cron")
        self.assertEqual(self.pins["plugins"][_PREFIX + "cron"]["cargoHash"], _CARGO_HASH)

        manifest.write_text(_CARGO_MANIFEST.replace('serde = "1"', 'serde = "^2"'))
        for verify in (True, False):
            with self.subTest(verify=verify):
                with patch("aoe_plugin_dependencies.subprocess.run",
                           return_value=subprocess.CompletedProcess(["nix"], 1, stderr="failed to select serde")):
                    with self.assertRaisesRegex(ValueError, "failed to select serde"):
                        self.refresh("cron", verify=verify)
                self.assertEqual(self.pins["plugins"][_PREFIX + "cron"]["cargoHash"], _CARGO_HASH)

    def test_cron_rejects_resolution_failure_even_after_rehashing(self):
        self.set_up_cron()
        (self.new / "Cargo.toml").write_text(_CARGO_MANIFEST.replace('serde = "1"', 'serde = "^2"'))
        (self.new / "Cargo.lock").write_text("# New lock comment\n" + _CARGO_LOCK)
        failed_resolution = subprocess.CompletedProcess(["nix"], 1, stderr="failed to select serde")
        with patch("aoe_plugin_dependencies.subprocess.run", side_effect=[_cargo_probe_result(), failed_resolution]):
            with self.assertRaisesRegex(ValueError, "failed to select serde"):
                self.refresh("cron")
        self.assertEqual(self.pins["plugins"][_PREFIX + "cron"]["cargoHash"], _CARGO_HASH)

    def test_cron_hash_tracks_raw_lock_bytes_and_refuses_new_registries(self):
        self.set_up_cron()
        (self.new / "Cargo.lock").write_text("# New lock comment\n" + _CARGO_LOCK)
        with patch("aoe_plugin_dependencies.subprocess.run",
                   side_effect=[_cargo_probe_result(), subprocess.CompletedProcess(["nix"], 0, stderr="")]):
            self.refresh("cron")
        self.assertEqual(self.pins["plugins"][_PREFIX + "cron"]["cargoHash"], _CARGO_NEXT_HASH)

        (self.new / "Cargo.lock").write_text(_CARGO_LOCK.replace("https://github.com/rust-lang/crates.io-index",
                                                                "https://registry.example.org/index"))
        with self.assertRaisesRegex(ValueError, "unsupported Cargo lock package source"):
            self.refresh("cron")

    def test_manifest_only_pin_rejects_a_runtime_even_when_verifying_an_existing_pin(self):
        for worker in ("grok", "prime-agent"):
            with self.subTest(worker=worker), self.assertRaisesRegex(
                ValueError, f"{worker}: manifest-only plugin declares a runtime",
            ):
                refresh_dependencies(self.pins, {_PREFIX + worker: (self.new, self.new)},
                                     root=self.root, verify=True)

    def test_reminders_rejects_changes_to_binary_consumer(self):
        for source in (self.old, self.new):
            (source / "scripts").mkdir()
            (source / "scripts/write_worker_launcher.py").write_text("# launcher\n")
            _write_python_worker(source, "reminders", 'COMMAND = ["remindctl", "show", "all"]\n')
            (source / "README.md").write_text("Requires remindctl.\n")
        pin = {
            "url": "https://github.com/openclaw/remindctl/releases/download/v0.4.0/remindctl-macos.zip",
            "hash": "sha256:" + "a" * 64,
        }
        (self.new / "README.md").write_text("Requires remindctl.\n\nExtra documentation.\n")
        for verify in (True, False):
            with self.subTest(verify=verify):
                with self.assertRaisesRegex(ValueError, "missing or malformed independent remindctl pin"):
                    self.refresh("reminders", verify=verify)
                self.pins["remindctl"] = {**pin, "hash": "invalid"}
                with self.assertRaisesRegex(ValueError, "invalid independent remindctl archive"):
                    self.refresh("reminders", verify=verify)
                self.pins["remindctl"] = pin.copy()
                command = ["nix", "store", "prefetch-file", "--expected-hash", pin["hash"], pin["url"]]
                with patch("aoe_plugin_dependencies.subprocess.run",
                           side_effect=subprocess.CalledProcessError(1, command)):
                    with self.assertRaisesRegex(ValueError, "reminders:.*returned non-zero"):
                        self.refresh("reminders", verify=verify)
                with patch("aoe_plugin_dependencies.subprocess.run") as prefetch:
                    self.refresh("reminders", verify=verify)
                prefetch.assert_called_once_with(command, check=True, stdout=subprocess.DEVNULL, timeout=300)
                self.assertEqual(self.pins.pop("remindctl"), pin)
        self.pins["remindctl"] = pin
        entry = self.new / "src/aoe_reminders_plugin/main.py"
        self.assert_rejects_moved_python_worker("reminders", entry)
        entry.write_text('COMMAND = ["remindctl", "list", "--new-flag"]\n')
        with self.assertRaisesRegex(ValueError, "review the independent remindctl pin"):
            self.refresh("reminders")

    def test_desks_checks_layout_and_refuses_packaging_or_launcher_drift(self):
        def write_desks(root, launcher="# launcher\n"):
            for rel in (
                "desks/__main__.py",
                "desk_core/worker.py",
                "desk_terminal/__main__.py",
                "scripts/write_worker_launcher.py",
            ):
                target = root / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(launcher if rel.endswith("write_worker_launcher.py") else "# ok\n")

        write_desks(self.old)
        write_desks(self.new)
        self.refresh("desks")
        check_lock_pins(self.pins, {_PREFIX + "desks": self.new})

        # Missing or symlinked required entry fails closed in both check and refresh.
        terminal = self.new / "desk_terminal/__main__.py"
        terminal.unlink()
        with self.assertRaisesRegex(ValueError, "Nix Desks package requires a regular source file: desk_terminal/__main__.py"):
            check_lock_pins(self.pins, {_PREFIX + "desks": self.new})
        with self.assertRaisesRegex(ValueError, "Nix Desks package requires a regular source file: desk_terminal/__main__.py"):
            self.refresh("desks")
        elsewhere = self.new / "other.py"
        elsewhere.write_text("# other\n")
        terminal.symlink_to(elsewhere)
        with self.assertRaisesRegex(ValueError, "Nix Desks package requires a regular source file: desk_terminal/__main__.py"):
            check_lock_pins(self.pins, {_PREFIX + "desks": self.new})
        with self.assertRaisesRegex(ValueError, "Nix Desks package requires a regular source file: desk_terminal/__main__.py"):
            self.refresh("desks")
        terminal.unlink()
        elsewhere.unlink()
        terminal.write_text("# ok\n")

        # Unexpected Python packaging file (regular or symlink) fails closed in both check and refresh.
        for marker in ("pyproject.toml", "requirements.txt", "uv.lock", "setup.py", "setup.cfg"):
            with self.subTest(marker=marker):
                path = self.new / marker
                path.write_text("[project]\n")
                with self.assertRaisesRegex(ValueError, f"Desks added Python packaging file {marker}"):
                    check_lock_pins(self.pins, {_PREFIX + "desks": self.new})
                with self.assertRaisesRegex(ValueError, f"Desks added Python packaging file {marker}"):
                    self.refresh("desks")
                path.unlink()
                path.symlink_to(terminal)
                with self.assertRaisesRegex(ValueError, f"Desks added Python packaging file {marker}"):
                    check_lock_pins(self.pins, {_PREFIX + "desks": self.new})
                with self.assertRaisesRegex(ValueError, f"Desks added Python packaging file {marker}"):
                    self.refresh("desks")
                path.unlink()

        # Launcher script drift across bumps fails closed in refresh_dependencies.
        (self.new / "scripts/write_worker_launcher.py").write_text("# changed launcher\n")
        with self.assertRaisesRegex(ValueError, "scripts/write_worker_launcher.py changed"):
            self.refresh("desks")


if __name__ == "__main__":
    unittest.main()
