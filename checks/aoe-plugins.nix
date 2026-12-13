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
  ungranted = configure { enableWeb = true; };
  rust =
    inputs.agent-of-empires.checks.${pkgs.stdenv.hostPlatform.system}.aoe-test.overrideAttrs
      (previousAttrs: {
        patches = package.aoeUnwrapped.patches;
        env = (previousAttrs.env or { }) // (package.aoeUnwrapped.env or { });
        nativeBuildInputs = previousAttrs.nativeBuildInputs ++ [ pkgs.tmux ];
        # The HTTP client error-header regression binds a loopback listener.
        __darwinAllowLocalNetworking = pkgs.stdenv.hostPlatform.isDarwin;
        checkPhase = ''
          runHook preCheck
          cargoWithProfile test --locked --package agent-of-empires --package aoe-daemon-client --lib -- \
            nix_catalog_ nix_featured_discovery ownership_change_ plugin_settings_merge_tests \
            managed_worker_ managed_plugin_refusal plugin_failures_use_fixed_headers \
            reconcile_plans_only_exactly_granted_nix_workers nix_freebuf_ every_error_code_round_trips \
            local_plugin_jobs_pin_consent_and_preserve_dev_source plugin_manager::mouse_tests \
            lifecycle_jobs_start_and_stop_live_workers daemon_update_survives_tui_runtime_shutdown \
            plugin::host::tests::restart_worker plugin::host::tests::reconcile_ \
            committed_disable_recovers_crashed_worker_during_another_restart \
            legacy_dev_install_unlinks_only_a_corroborated_entry \
            settings_loads_manual_plugin_missing_from_registry_cache \
            settings_reports_conflicts_without_losing_other_edits \
            plugin_resync_invalidates_affected_editors_and_rebinds_unrelated_fields \
            update_check_uses_refreshed_embedded_registry discovery_uses_refreshed_embedded_registry \
            telemetry::plugins::tests \
            --test-threads=1
          runHook postCheck
        '';
      });
  web = package.aoeWebFrontend.overrideAttrs (previousAttrs: {
    pname = "${previousAttrs.pname}-test";
    buildPhase = ''
      runHook preBuild
      npm run test:unit -- \
        src/components/settings/__tests__/{PluginsSettings,PluginJobProgressModal}.test.tsx
      runHook postBuild
    '';
    installPhase = ''touch "$out"'';
  });
in
assert empty.aoePluginCatalog == null && empty.aoePlugins == { };
assert builtins.attrNames subset.aoePlugins == [ github ];
assert !(builtins.tryEval (toString unknown.aoePluginCatalog)).success;
assert package.aoeUnwrapped.drvPath == ungranted.aoeUnwrapped.drvPath;
assert package.aoePluginCatalog.drvPath != ungranted.aoePluginCatalog.drvPath;
assert empty.aoeUnwrapped.drvPath == subset.aoeUnwrapped.drvPath;
assert empty.aoeUnwrapped.drvPath == (configure { }).aoeUnwrapped.drvPath;
{
  aoe-plugins =
    pkgs.runCommand "check-aoe-plugins"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.tmux
        ];
      }
      ''
        export HOME="$TMPDIR/home"
        # Keep the daemon socket below the Darwin sockaddr_un limit.
        export XDG_CONFIG_HOME="$TMPDIR/c"
        export XDG_DATA_HOME="$HOME/.local/share"
        export XDG_CACHE_HOME="$HOME/.cache"
        export XDG_RUNTIME_DIR="$TMPDIR/run"
        export TMUX_TMPDIR="$TMPDIR/tmux"
        unset TMUX
        mkdir -m 700 -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$TMUX_TMPDIR"
        python3 - ${lib.getExe package} ${package.aoePluginCatalog} ${expected} \
          ${inputs.agent-of-empires}/plugins/featured.toml ${darwin} <<'PY'
        import asyncio
        import http.client
        import json
        import os
        import socket
        import subprocess
        import sys
        import time
        import tomllib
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
        assert (Path(binary).parents[1] / "libexec/aoe-freebuf-tmux").samefile(binary)
        assert aoe("outdated").stdout.strip() == "No plugins can be updated through AoE."
        for plugin, metadata in expected.items():
            versions = featured[plugin]["versions"]
            latest = max(versions, key=lambda version: tuple(map(int, version.split("."))))
            assert metadata == {"version": latest, "treeHash": versions[latest]}, (plugin, metadata)
            assert managed[plugin].split()[:3] == [plugin, latest, "featured"], managed[plugin]
            state = "enabled" if plugin == "${kanban}" else "needs approval"
            assert managed[plugin].endswith(state), managed[plugin]
            root = catalog / "plugins" / plugin
            assert aoe("hash", str(root)).stdout.strip() == metadata["treeHash"], plugin

        # Exercise the actual packaged launchers in an isolated home.
        # Board gets a real host below.
        probe_env = {key: os.environ[key] for key in
                     ("HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_RUNTIME_DIR", "TMPDIR")}
        probe_env["PATH"] = ""

        def probe(command, cwd):
            result = subprocess.run(
                command, cwd=cwd, env=probe_env, stdin=subprocess.DEVNULL,
                capture_output=True, text=True, timeout=10,
            )
            assert result.returncode == 0, (command, result.returncode, result.stdout, result.stderr)
            return result.stdout

        async def probe_cron(command, cwd):
            # Cron reads its jobs setting before exiting on EOF. Wait for the
            # request so closing stdin cannot race the pending RPC registration.
            worker = await asyncio.create_subprocess_exec(
                *command, cwd=cwd, env=probe_env, stdin=asyncio.subprocess.PIPE,
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            )
            try:
                request = json.loads(await asyncio.wait_for(worker.stdout.readline(), 10))
                assert request["method"] == "config.get" and request["params"] == {"key": "jobs"}, request
                reply = json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": {"value": []}})
                stdout, stderr = await asyncio.wait_for(worker.communicate((reply + "\n").encode()), 10)
                assert worker.returncode == 0, (command, worker.returncode, stdout, stderr)
            finally:
                if worker.returncode is None:
                    worker.kill()
                    await worker.wait()

        for plugin in sorted(expected.keys() - {"${kanban}"}):
            root = catalog / "plugins" / plugin
            runtime = tomllib.loads((root / "aoe-plugin.toml").read_text()).get("runtime")
            if runtime is not None:
                command, *args = runtime["command"]
                command = [root / command, *args]
                if plugin == "agent-of-empires.cron":
                    asyncio.run(probe_cron(command, root))
                else:
                    probe(command, root)
                print(f"{plugin}: packaged worker started and exited on EOF")

        if platform == "darwin":
            root = catalog / "plugins/agent-of-empires.reminders"
            assert "remindctl" in probe([root / ".aoe-build/bin/remindctl", "--help"], root)

        class UnixConnection(http.client.HTTPConnection):
            def __init__(self, path):
                super().__init__("localhost", timeout=1)
                self.path = path

            def connect(self):
                self.sock = socket.socket(socket.AF_UNIX)
                self.sock.settimeout(self.timeout)
                self.sock.connect(str(self.path))

        def get(path, route):
            connection = UnixConnection(path)
            try:
                connection.request("GET", route)
                response = connection.getresponse()
                assert response.status == 200, (route, response.status)
                return json.load(response)
            finally:
                connection.close()

        # Only the approved Board worker can publish this entry over its AoE RPC channel.
        log_path = Path("aoe-daemon.log")
        with log_path.open("w") as log, subprocess.Popen(
            [binary, "serve", "--foreground", "--core-only"],
            stdout=log, stderr=subprocess.STDOUT,
        ) as daemon:
            try:
                deadline = time.monotonic() + 30
                endpoint = Path(os.environ["XDG_CONFIG_HOME"]) / "agent-of-empires/daemon/api.sock"
                while time.monotonic() < deadline and daemon.poll() is None:
                    try:
                        snapshot = get(endpoint, "/api/plugins/ui-state")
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
                grants = {plugin["id"] for plugin in get(endpoint, "/api/plugins")["plugins"] if plugin["granted"]
                          and plugin["id"] in expected}
                assert grants == {"${kanban}"}, grants
                print("AoE daemon: approved Board published its state; only Board has a valid grant")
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
      '';
  aoe-plugins-rust = rust;
  aoe-plugins-web = web;
}
