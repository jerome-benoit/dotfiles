"""Exercise provider discovery and snapshot cleanup for read-only plugin sources."""

import hashlib
import os
from pathlib import Path
import subprocess
import stat
import sys
import tempfile

from hermes_cli.home_data_layout import PROVIDER_PLUGIN_SNAPSHOT_PARTS


def tree_state(root):
    state = {}
    for path in [root, *root.rglob("*")]:
        info = path.lstat()
        payload = os.readlink(path) if path.is_symlink() else (
            hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else None
        )
        state[str(path.relative_to(root))] = (stat.S_IMODE(info.st_mode), payload)
    return state


assert os.geteuid() != 0, "Provider permission regressions require an unprivileged process"


if len(sys.argv) == 2:
    plugin = Path(sys.argv[1]).resolve()
    original = tree_state(plugin)
    with tempfile.TemporaryDirectory(prefix="hermes-provider-check-") as temporary:
        home = Path(temporary)
        state = home / "hermes"
        (state / "plugins").mkdir(parents=True)
        (state / "plugins" / "github-copilot").symlink_to(plugin, target_is_directory=True)
        (state / "config.yaml").write_text("model:\n  provider: nous\n")
        fixture = home / "snapshot-sources"
        source = fixture / "readonly-provider"
        external = fixture / "external-resource"
        for directory in (source, external):
            directory.mkdir(parents=True)
            resource = directory / "resource.txt"
            resource.write_text("immutable resource\n")
            resource.chmod(0o444)
        (source / "linked-resource").symlink_to(external, target_is_directory=True)
        source.chmod(0o555)
        external.chmod(0o555)
        originals = tree_state(source), tree_state(external)
        try:
            subprocess.run(
                [sys.executable, "-I", "-B", __file__, "--discover", str(state), str(fixture)],
                env={"HOME": str(home), "HERMES_HOME": str(state), "PATH": os.defpath},
                check=True,
            )
            store = state.joinpath(*PROVIDER_PLUGIN_SNAPSHOT_PARTS)
            leftovers = [entry for entry in store.iterdir() if entry.is_dir()]
            assert not leftovers, f"Provider snapshots left after exit: {leftovers}"
            assert tree_state(source) == originals[0], "Snapshot cleanup mutated its source"
            assert tree_state(external) == originals[1], "Snapshot cleanup mutated the external target"
        finally:
            for directory in (source, external):
                if directory.is_dir() and not directory.is_symlink():
                    directory.chmod(0o755)
    assert tree_state(plugin) == original, "Discovery mutated the declarative plugin source"
    print("Declarative Copilot discovery, offline request projection and snapshot cleanup passed")
else:
    flag, state, fixture = sys.argv[1:]
    assert flag == "--discover", flag

    import providers
    from providers.plugin_reload import _snapshot
    from hermes_cli.plugins import PluginManager

    PluginManager().discover_and_load(force=True)
    profile = providers.get_provider_profile("copilot")
    assert profile is not None, providers.plugin_load_error("github-copilot")
    assert providers.get_provider_profile("copilot-acp") is not None
    for model, effort, expected in (
        ("gpt-6-astra", "max", "max"),
        ("gemini-4-carbon", "max", "high"),
        ("claude-opus-5.5", "xhigh", "xhigh"),
    ):
        extra, top = profile.build_api_kwargs_extras(
            model=model,
            reasoning_config={"enabled": True, "effort": effort},
            supports_reasoning=True,
        )
        assert extra == {} and top == {"reasoning_effort": expected}, (model, extra, top)
        print(model, effort, "=>", top)
    assert profile.build_api_kwargs_extras(
        model="gemini-4-carbon",
        reasoning_config={"enabled": False, "effort": "high"},
        supports_reasoning=True,
    ) == ({}, {})
    store = Path(state).joinpath(*PROVIDER_PLUGIN_SNAPSHOT_PARTS)
    assert any(store.glob("*/*/github-copilot/__init__.py")), "Discovery did not create a snapshot"
    source = Path(fixture) / "readonly-provider"
    external = Path(fixture) / "external-resource"
    originals = tree_state(source), tree_state(external)
    copied = _snapshot(source, "readonly-provider")
    assert (tree_state(source), tree_state(external)) == originals, "Snapshot publication mutated an input"
    assert (copied / "linked-resource/resource.txt").read_text() == "immutable resource\n"
    assert not (copied / "linked-resource").is_symlink(), "Snapshot retained an external directory link"
    assert all(path.stat().st_mode & stat.S_IWUSR for path in (copied, copied / "linked-resource"))

    with tempfile.TemporaryDirectory(dir=state) as temporary:
        source = Path(temporary) / "broken-provider"
        source.mkdir()
        (source / "__init__.py").touch()
        nested = source / "readonly"
        nested.mkdir()
        (nested / "resource.txt").write_text("immutable resource\n")
        nested.chmod(0o555)
        (source / "missing-resource").symlink_to("absent")
        source.chmod(0o555)
        original = tree_state(source)
        try:
            try:
                _snapshot(source, "broken-provider")
            except OSError:
                pass
            else:
                raise AssertionError("Snapshot unexpectedly accepted a dangling resource link")
            assert not list(store.glob("*/broken-provider/.copy-*")), "Partial snapshot left after failed copy"
            assert tree_state(source) == original, "Failed copy mutated its source"
        finally:
            source.chmod(0o755)
            nested.chmod(0o755)
