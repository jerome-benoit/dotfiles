{
  pkgs,
  home-manager,
  inputs,
}:
let
  inherit (pkgs) lib;
  configure =
    settings:
    (home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      extraSpecialArgs = { inherit inputs; };
      modules = [
        ../home-manager/modules/core/lib.nix
        ../home-manager/modules/development/aoe.nix
        {
          home = {
            username = "aoe-check";
            homeDirectory = "/home/aoe-check";
            stateVersion = "26.05";
          };
          modules.development.aoe = {
            enable = true;
          }
          // settings;
        }
      ];
    }).config.modules.development.aoe.package;
  github = "agent-of-empires.github";
  kanban = "agent-of-empires.kanban";
  packages = (configure { }).aoePlugins;
  package = configure {
    enableWeb = true;
    pluginGrants = {
      ${kanban} = packages.${kanban}.treeHash;
      "agent-of-empires.cron" = "sha256:0000000000000000000000000000000000000000000000000000000000000000";
    };
  };
  darwin = if pkgs.stdenv.hostPlatform.isDarwin then "darwin" else "other";
  expected = pkgs.writeText "aoe-expected-plugins.json" (
    builtins.toJSON (
      lib.mapAttrs (_: plugin: { inherit (plugin) version treeHash; }) package.aoePlugins
    )
  );
  empty = configure { plugins = [ ]; };
  subset = configure { plugins = [ github ]; };
  unknown = configure { plugins = [ "does.not.exist" ]; };
in
assert empty.aoePluginCatalog == null && empty.aoePlugins == { };
assert builtins.attrNames subset.aoePlugins == [ github ];
assert !(builtins.tryEval (toString unknown.aoePluginCatalog)).success;
pkgs.runCommand "check-aoe-plugins"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.tmux
    ];
    __darwinAllowLocalNetworking = true;
  }
  ''
    export HOME="$TMPDIR/home"
    export XDG_CONFIG_HOME="$HOME/.config"
    export XDG_DATA_HOME="$HOME/.local/share"
    export XDG_CACHE_HOME="$HOME/.cache"
    export XDG_RUNTIME_DIR="$TMPDIR/run"
    export TMUX_TMPDIR="$TMPDIR/tmux"
    unset TMUX
    mkdir -m 700 -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$TMUX_TMPDIR"
    python3 - ${lib.getExe package} ${package.aoePluginCatalog} ${expected} \
      ${inputs.agent-of-empires}/plugins/featured.toml ${darwin} <<'PY'
    import json
    import socket
    import subprocess
    import sys
    import time
    import tomllib
    from urllib.request import ProxyHandler, build_opener
    from pathlib import Path

    binary, catalog, expected_file, featured_file, platform = sys.argv[1:]
    catalog = Path(catalog)
    expected = json.loads(Path(expected_file).read_text())
    featured = tomllib.loads(Path(featured_file).read_text())["plugins"]
    if platform != "darwin":
        featured.pop("agent-of-empires.reminders")
    assert expected.keys() == featured.keys(), (expected.keys(), featured.keys())

    def aoe(*args):
        return subprocess.run([binary, "plugin", *args], check=True, capture_output=True, text=True)

    result = aoe("list")
    assert not any(line.startswith("warning:") for line in result.stderr.splitlines()), result.stderr
    managed = {line.split()[0]: line for line in result.stdout.splitlines()
               if line.startswith("agent-of-empires.")}
    assert set(managed) == set(expected), result.stdout
    for plugin, metadata in expected.items():
        versions = featured[plugin]["versions"]
        latest = max(versions, key=lambda version: tuple(map(int, version.split("."))))
        assert metadata == {"version": latest, "treeHash": versions[latest]}, (plugin, metadata)
        assert managed[plugin].split()[:3] == [plugin, latest, "featured"], managed[plugin]
        state = "enabled" if plugin == "${kanban}" else "needs approval"
        assert managed[plugin].endswith(state), managed[plugin]
        root = catalog / "plugins" / plugin
        assert aoe("hash", str(root)).stdout.strip() == metadata["treeHash"], plugin

    # Only the approved Board worker can publish this entry over its AoE RPC channel.
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    opener = build_opener(ProxyHandler({}))
    log_path = Path("aoe-daemon.log")
    with log_path.open("w") as log, subprocess.Popen(
        [binary, "serve", "--foreground", "--no-open", "--host", "127.0.0.1",
         "--port", str(port), "--no-auth", "--behind-proxy", "--allowed-host", "127.0.0.1"],
        stdout=log, stderr=subprocess.STDOUT,
    ) as daemon:
        try:
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline and daemon.poll() is None:
                try:
                    with opener.open(f"http://127.0.0.1:{port}/api/plugins/ui-state", timeout=1) as response:
                        snapshot = json.load(response)
                    if any(entry["plugin_id"] == "${kanban}" and entry["slot"] == "page"
                           and entry["id"] == "board" for entry in snapshot["entries"]):
                        break
                except OSError:
                    pass
                time.sleep(0.1)
            else:
                raise AssertionError(log_path.read_text())
            assert not any(
                entry["plugin_id"] != "${kanban}" for entry in snapshot["entries"]
            ), snapshot
            worker_logs = list(Path.home().rglob("plugin-workers/*.log"))
            assert [p.name.split("_", 1)[0] for p in worker_logs] == ["${kanban}"], worker_logs
            print("AoE daemon: approved Board published its state; no unapproved workers launched")
        finally:
            if daemon.poll() is None:
                daemon.terminate()
                try:
                    daemon.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    daemon.kill()
                    daemon.wait()
    PY
    touch "$out"
  ''
