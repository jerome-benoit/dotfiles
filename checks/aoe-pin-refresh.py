#!/usr/bin/env python3
import contextlib
import hashlib
import importlib.util
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
spec = importlib.util.spec_from_file_location("refresh_aoe_plugins", ROOT / "scripts/refresh-aoe-plugins.py")
refresh = importlib.util.module_from_spec(spec)
spec.loader.exec_module(refresh)

PLUGIN = "agent-of-empires.github"
REPO = "plugin-github"
OLD = "a" * 40
NEW = "b" * 40
WRONG = "c" * 40
OLD_AOE = "d" * 40
NEW_AOE = "e" * 40
OLD_HASH = "sha256-" + "A" * 43 + "="
NEW_HASH = "sha256-" + "B" * 43 + "="


class PinRefreshTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.dir = Path(temp.name)
        self.old = self.plugin_tree("old", "1.0.0")
        self.new = self.plugin_tree("new", "1.1.0")
        self.wrong = self.plugin_tree("wrong", "1.1.0")
        (self.wrong / "extra.txt").write_text("retagged content\n")
        self.old_attestation = refresh.tree_hash(self.old)
        self.new_attestation = refresh.tree_hash(self.new)
        source = f"gh:agent-of-empires/{REPO}"
        self.previous = {PLUGIN: {"source": source, "versions": {"1.0.0": self.old_attestation}}}
        self.current = {PLUGIN: {"source": source, "versions": {"1.0.0": self.old_attestation, "1.1.0": self.new_attestation}}}
        self.pins = self.dir / "pins.json"
        self.pins.write_text(json.dumps({
            "plugins": {PLUGIN: {
                "repo": REPO, "version": "1.0.0", "rev": OLD, "hash": OLD_HASH,
                "treeHash": self.old_attestation,
            }},
            "unrelated": {"version": "1.0.0"},
        }))
        self.original = self.pins.read_bytes()
        self.host_version = "1.28.0"
        self.host_api = 38

    def plugin_tree(self, name, version):
        root = self.dir / name
        root.mkdir()
        self.write_manifest(root, version, 'api_version = 4\naoe_version = ">=1.28.0, <2.0.0"\n')
        return root

    def write_manifest(self, root, version, compatibility):
        (root / "aoe-plugin.toml").write_text(
            f'id = "{PLUGIN}"\nname = "GitHub"\nversion = "{version}"\n{compatibility}'
        )

    def incoming_catalog(self, compatibility):
        self.write_manifest(self.new, "1.1.0", compatibility)
        return {PLUGIN: {**self.current[PLUGIN], "versions": {"1.1.0": refresh.tree_hash(self.new)}}}

    def invoke(self, mode, *, candidates=(WRONG, NEW), current=None, dependencies=None):
        if current is None:
            current = self.current
        source = {OLD: (self.old, OLD_HASH), NEW: (self.new, NEW_HASH), WRONG: (self.wrong, NEW_HASH)}
        argv = ["refresh-aoe-plugins.py", mode, "--previous-aoe-rev", OLD_AOE, "--aoe-rev", NEW_AOE, "--pins", str(self.pins)]
        output = io.StringIO()
        if dependencies is None:
            dependencies = lambda *_args, **_kwargs: None
        host_root = f"https://raw.githubusercontent.com/agent-of-empires/agent-of-empires/{NEW_AOE}"
        upstream = {
            f"{host_root}/Cargo.toml": f'[package]\nversion = "{self.host_version}"\n',
            f"{host_root}/aoe-plugin-api/src/lib.rs": f"pub const API_VERSION: u32 = {self.host_api};\n",
            f"{host_root}/aoe-plugin-api/src/capability.rs":
                'pub const KNOWN_CAPABILITIES: &[&str] = &[\n    "net",\n];\n',
        }
        with (
            patch.object(sys, "argv", argv),
            patch.object(refresh, "urlopen", side_effect=lambda url, **_: io.BytesIO(upstream[url].encode())),
            patch.object(refresh, "featured", side_effect={OLD_AOE: self.previous, NEW_AOE: current}.__getitem__),
            patch.object(refresh, "tag_commits", return_value=candidates),
            patch.object(refresh, "prefetch", side_effect=lambda _repo, rev: source[rev]),
            patch.object(refresh, "refresh_dependencies", side_effect=dependencies),
            contextlib.redirect_stderr(output),
            contextlib.redirect_stdout(output),
        ):
            return refresh.main(), output.getvalue()

    def test_check_is_read_only_and_update_selects_attested_tag(self):
        self.assertEqual(self.invoke("--check")[0], 1)
        self.assertEqual(self.pins.read_bytes(), self.original)
        self.assertEqual(self.invoke("--update")[0], 0)
        result = json.loads(self.pins.read_bytes())
        self.assertEqual(result["plugins"][PLUGIN], {
            "repo": REPO, "version": "1.1.0", "rev": NEW, "hash": NEW_HASH,
            "treeHash": self.new_attestation,
        })
        self.assertEqual(result["unrelated"], {"version": "1.0.0"})
        updated = self.pins.read_bytes()
        self.assertEqual(self.invoke("--update", candidates=())[0], 0)
        self.assertEqual(self.pins.read_bytes(), updated)
        self.assertEqual(self.invoke("--check", candidates=())[0], 0)

    def test_hold_preserves_the_attested_version_until_released(self):
        pins = json.loads(self.original)
        pins["plugins"][PLUGIN]["hold"] = True
        self.pins.write_text(json.dumps(pins))
        held = self.pins.read_bytes()
        for mode in ("--check", "--update"):
            status, message = self.invoke(mode, candidates=())
            self.assertEqual(status, 0, message)
            self.assertEqual(self.pins.read_bytes(), held)

        del pins["plugins"][PLUGIN]["hold"]
        self.pins.write_text(json.dumps(pins))
        self.assertEqual(self.invoke("--update", candidates=(NEW,))[0], 0)
        self.assertEqual(json.loads(self.pins.read_bytes())["plugins"][PLUGIN]["rev"], NEW)

    def test_hold_requires_a_boolean_without_writing(self):
        for hold in ("false", 1, None):
            pins = json.loads(self.original)
            pins["plugins"][PLUGIN]["hold"] = hold
            invalid = json.dumps(pins).encode()
            self.pins.write_bytes(invalid)
            for mode in ("--check", "--update"):
                with self.subTest(hold=hold, mode=mode):
                    status, message = self.invoke(mode)
                    self.assertEqual(status, 1)
                    self.assertIn(f"{PLUGIN}: hold must be a boolean", message)
                    self.assertEqual(self.pins.read_bytes(), invalid)

    def test_hold_rejects_removed_or_changed_attestation_without_writing(self):
        pins = json.loads(self.original)
        pins["plugins"][PLUGIN]["hold"] = True
        self.pins.write_text(json.dumps(pins))
        held = self.pins.read_bytes()
        for old_entry, reason in (
            ({}, "is absent from the featured index"),
            ({"1.0.0": self.new_attestation}, "featured attestation changed"),
        ):
            current = {PLUGIN: {**self.current[PLUGIN], "versions": {
                **old_entry, "1.1.0": self.new_attestation,
            }}}
            for mode in ("--check", "--update"):
                with self.subTest(mode=mode, reason=reason):
                    status, message = self.invoke(mode, current=current, candidates=())
                    self.assertEqual(status, 1)
                    self.assertIn(reason, message)
                    self.assertEqual(self.pins.read_bytes(), held)

    def test_both_modes_reject_stale_artifacts_and_dependencies_even_when_attested(self):
        pin = json.loads(self.original)
        pin["plugins"][PLUGIN]["hash"] = NEW_HASH
        self.pins.write_text(json.dumps(pin))
        stale_hash = self.pins.read_bytes()
        for mode in ("--check", "--update"):
            status, message = self.invoke(mode, current=self.previous)
            self.assertEqual(status, 1)
            self.assertIn("fetched source does not match", message)
            self.assertEqual(self.pins.read_bytes(), stale_hash)

        self.pins.write_bytes(self.original)

        def recompute(expected, *_args, **_kwargs):
            expected["unrelated"]["version"] = "2.0.0"

        for mode in ("--check", "--update"):
            status, message = self.invoke(mode, current=self.previous, dependencies=recompute)
            self.assertEqual(status, 1)
            self.assertIn("dependency pins do not match", message)
            self.assertEqual(self.pins.read_bytes(), self.original)

    def test_invalid_archive_does_not_hide_an_attested_alternative(self):
        (self.wrong / ".aoe-build").mkdir()
        status, message = self.invoke("--update", candidates=(WRONG,))
        self.assertEqual(status, 1)
        self.assertIn("ships an unattested .aoe-build directory", message)
        self.assertEqual(self.pins.read_bytes(), self.original)
        self.assertEqual(self.invoke("--update")[0], 0)
        self.assertEqual(json.loads(self.pins.read_bytes())["plugins"][PLUGIN]["rev"], NEW)

    def test_update_rejects_attested_incompatible_incoming_without_writing(self):
        for compatibility, expected in (
            ('api_version = 39\n', "api_version 39 is not supported"),
            ('api_version = 4\naoe_version = ">=1.28.1"\n', "excludes pinned AoE 1.28.0"),
            ('api_version = 4\naoe_version = ">=1.0.0, <1.28.0"\n', "excludes pinned AoE 1.28.0"),
        ):
            with self.subTest(compatibility=compatibility):
                current = self.incoming_catalog(compatibility)
                status, message = self.invoke("--update", current=current)
                self.assertEqual(status, 1)
                self.assertIn(expected, message)
                self.assertEqual(self.pins.read_bytes(), self.original)

    def test_rejects_unknown_capability_without_publishing_pin(self):
        for capabilities, reason in (
            ('["net", "future.capability"]', "unsupported capabilities: future.capability"),
            ('["net", true]', "capabilities must be an array of strings"),
        ):
            with self.subTest(capabilities=capabilities):
                current = self.incoming_catalog(f'api_version = 4\ncapabilities = {capabilities}\n')
                status, message = self.invoke("--update", current=current)
                self.assertEqual(status, 1)
                self.assertIn(reason, message)
                self.assertEqual(self.pins.read_bytes(), self.original)
        current = self.incoming_catalog('api_version = 4\ncapabilities = ["net"]\n')
        self.assertEqual(self.invoke("--update", current=current)[0], 0)
        self.assertEqual(self.invoke("--check", current=current)[0], 0)

    def test_both_modes_reject_retained_pins_incompatible_with_selected_host(self):
        for version, api, expected in (
            ("1.28.0", 3, "api_version 4 is not supported"),
            ("2.0.0", 38, "excludes pinned AoE 2.0.0"),
        ):
            self.host_version, self.host_api = version, api
            for mode in ("--check", "--update"):
                with self.subTest(version=version, api=api, mode=mode):
                    status, message = self.invoke(mode, current=self.previous)
                    self.assertEqual(status, 1)
                    self.assertIn(expected, message)
                    self.assertEqual(self.pins.read_bytes(), self.original)

    def test_update_replaces_pin_incompatible_with_selected_host(self):
        self.host_version = "2.0.0+build.9"
        current = self.incoming_catalog('api_version = 38\naoe_version = ">=2.0.0, <3.0.0"\n')
        self.assertEqual(self.invoke("--update", current=current)[0], 0)
        self.assertEqual(self.invoke("--check", current=current)[0], 0)

    def test_update_accepts_manifest_without_optional_host_range(self):
        current = self.incoming_catalog('api_version = 1\n')
        self.assertEqual(self.invoke("--update", current=current)[0], 0)
        self.assertEqual(self.invoke("--check", current=current)[0], 0)

    def test_update_fails_closed_outside_supported_compatibility_shape(self):
        for compatibility, expected in (
            ('api_version = true\n', "api_version True is not supported"),
            ('api_version = 0\n', "api_version 0 is not supported"),
            ('api_version = 3\naoe_version = ">=1.0.0"\n', "aoe_version requires api_version >= 4"),
            ('api_version = 4\naoe_version = 1\n', "unsupported aoe_version"),
            ('api_version = 4\naoe_version = "^1.0.0"\n', "unsupported aoe_version"),
            ('api_version = 4\naoe_version = ">=1.0.0 <2.0.0"\n', "unsupported aoe_version"),
            ('api_version = 4\naoe_version = ">=\\t1.0.0"\n', "unsupported aoe_version"),
            ('api_version = 4\naoe_version = ">=1.0"\n', "unsupported aoe_version"),
            ('api_version = 4\naoe_version = ">=1.28.0-rc.1"\n', "unsupported aoe_version"),
            ('api_version = 4\naoe_version = "<18446744073709551616.0.0"\n', "SemVer component exceeds u64"),
        ):
            with self.subTest(compatibility=compatibility):
                current = self.incoming_catalog(compatibility)
                status, message = self.invoke("--update", current=current)
                self.assertEqual(status, 1)
                self.assertIn(expected, message)
                self.assertEqual(self.pins.read_bytes(), self.original)

    def test_nightly_host_rejected_without_writing(self):
        self.host_version = "1.28.1-nightly.20261214"
        status, message = self.invoke("--update")
        self.assertEqual(status, 1)
        self.assertIn("expected stable SemVer", message)
        self.assertEqual(self.pins.read_bytes(), self.original)

    def test_noop_when_only_featured_metadata_changes(self):
        current = {PLUGIN: {**self.previous[PLUGIN], "suggestions": True}}
        self.assertEqual(self.invoke("--update", candidates=(), current=current)[0], 0)
        self.assertEqual(self.pins.read_bytes(), self.original)

    def test_wrong_tree_and_new_recipe_fail_without_writing(self):
        status, message = self.invoke("--update", candidates=(WRONG,))
        self.assertEqual(status, 1)
        self.assertIn("matching", message)
        self.assertEqual(self.pins.read_bytes(), self.original)
        status, message = self.invoke("--update", current={**self.current, "agent-of-empires.new": {}})
        self.assertEqual(status, 1)
        self.assertIn("review the packaging recipes", message)
        self.assertEqual(self.pins.read_bytes(), self.original)

    def test_failed_recipe_refresh_does_not_publish_source_pin(self):
        def reject(*_args, **_kwargs):
            raise ValueError("unsupported new worker layout")

        status, message = self.invoke("--update", dependencies=reject)
        self.assertEqual(status, 1)
        self.assertIn("unsupported new worker layout", message)
        self.assertEqual(self.pins.read_bytes(), self.original)

    def test_refresh_accepts_current_and_historical_build_metadata(self):
        version = "1.1.0+build.10"
        self.new = self.plugin_tree("metadata", version)
        digest = refresh.tree_hash(self.new)
        current = {PLUGIN: {**self.previous[PLUGIN], "versions": {
            "1.0.0+old": self.old_attestation,
            "1.1.0+build.9": self.new_attestation,
            version: digest,
        }}}
        self.assertEqual(self.invoke("--update", current=current)[0], 0)
        pin = json.loads(self.pins.read_bytes())["plugins"][PLUGIN]
        self.assertEqual((pin["version"], pin["treeHash"]), (version, digest))
        self.assertEqual(self.invoke("--check", current=current)[0], 0)

    def test_annotated_tag_uses_peeled_commit_without_dropping_metadata(self):
        version = "1.1.0+build.10"
        ref = f"refs/tags/v{version}"
        plain = f"refs/tags/{version}"
        tag_list = f"{WRONG}\t{ref}\n{NEW}\t{ref}^{{}}\n{NEW}\t{plain}\n"
        with patch.object(refresh, "run", return_value=tag_list) as git:
            self.assertEqual(refresh.tag_commits(REPO, version), (NEW,))
            git.assert_called_once_with("git", "ls-remote", "--tags",
                                        f"https://github.com/agent-of-empires/{REPO}.git",
                                        ref, ref + "^{}", plain, plain + "^{}")

    def test_tree_hash_covers_bytes_and_rejects_symlink(self):
        root = self.dir / "hash-fixture"
        root.mkdir()
        (root / "a").write_bytes(b"abc")
        expected = hashlib.sha256(b"aoe-plugin-tree-hash-v1\0file\0a\0\x03\0\0\0\0\0\0\0abc").hexdigest()
        self.assertEqual(refresh.tree_hash(root), f"sha256:{expected}")
        (root / "link").symlink_to(root / "a")
        with self.assertRaisesRegex(ValueError, "symlink"):
            refresh.tree_hash(root)


if __name__ == "__main__":
    unittest.main()
