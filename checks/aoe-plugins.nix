{
  pkgs,
  home-manager,
  inputs,
}:
let
  inherit (pkgs) lib;
  configFor =
    settings:
    (home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      extraSpecialArgs = { inherit inputs; };
      modules = [
        ../home-manager/modules/core/lib.nix
        ../home-manager/modules/development/aoe.nix
        ../home-manager/modules/development/omp.nix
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
    }).config;
  configure = settings: (configFor settings).modules.development.aoe.package;
  ompExtensionPath = ".omp/agent/extensions/agent-of-empires-omp";
  defaultConfig = configFor { };
  omp = defaultConfig.modules.development.omp.package;
  ompBundle = defaultConfig.home.file.${ompExtensionPath}.source;
  ompExtension = "${ompBundle}/index.ts";
  ompCompanion = "${ompBundle}/companion.ts";
  accepts = settings: (builtins.tryEval (configFor settings).home.activationPackage.drvPath).success;
  acceptsOptOut =
    package:
    accepts {
      inherit package;
      pluginGrants = { };
    };
  freebuf = "agent-of-empires.aoe-freebuf";
  github = "agent-of-empires.github";
  kanban = "agent-of-empires.kanban";
  packages = (configure { }).aoePlugins;
  package = configure {
    enableWeb = true;
    pluginGrants = {
      ${freebuf} = packages.${freebuf}.treeHash;
      ${kanban} = packages.${kanban}.treeHash;
      "agent-of-empires.cron" = "sha256:0000000000000000000000000000000000000000000000000000000000000000";
    };
  };
  darwin = if pkgs.stdenv.hostPlatform.isDarwin then "darwin" else "other";
  expected = pkgs.writeText "aoe-expected-plugins.json" (
    builtins.toJSON (
      lib.mapAttrs (_: plugin: {
        inherit (plugin) version treeHash;
        source = "gh:agent-of-empires/${plugin.pname}";
      }) package.aoePlugins
    )
  );
  empty = configure { plugins = [ ]; };
  subset = configure { plugins = [ github ]; };
  unknown = configure { plugins = [ "does.not.exist" ]; };
  grantedByDefault = configure { enableWeb = true; };
  explicitlyGranted = configure {
    enableWeb = true;
    pluginGrants = lib.mapAttrs (_: plugin: plugin.treeHash) packages;
  };
  ungranted = configure {
    enableWeb = true;
    pluginGrants = { };
  };
  catalogWithoutGrants = pkgs.linkFarm "aoe-catalog-without-grants" (
    removeAttrs grantedByDefault.aoePluginCatalog.entries [ "grants.json" ]
  );
  withCatalog =
    catalog:
    grantedByDefault.overrideAttrs (previous: {
      installPhase =
        builtins.replaceStrings
          [ (builtins.unsafeDiscardStringContext (toString grantedByDefault.aoePluginCatalog)) ]
          [ (toString catalog) ]
          previous.installPhase;
      passthru = previous.passthru // {
        aoePluginCatalog = catalog;
      };
    });
  catalogWithOpaqueGrants = pkgs.linkFarm "aoe-catalog-with-opaque-grants" (
    grantedByDefault.aoePluginCatalog.entries
    // {
      "grants.json" = pkgs.runCommand "aoe-opaque-grants.json" { } ''
        cp ${grantedByDefault.aoePluginCatalog.entries."grants.json"} "$out"
      '';
    }
  );
  catalogWithRewrittenOmpGrant = pkgs.linkFarm "aoe-catalog-with-rewritten-omp-grant" (
    grantedByDefault.aoePluginCatalog.entries
    // {
      "grants.json" = pkgs.writeTextFile {
        name = "aoe-plugin-grants.json";
        inherit (grantedByDefault.aoePluginCatalog.entries."grants.json") text;
        checkPhase = ''
          printf '%s' '{}' > "$target"
        '';
      };
    }
  );
  githubGrant = {
    ${github} = packages.${github}.treeHash;
  };
  aggregateCatalog = pkgs.linkFarm "aoe-aggregate-catalog" {
    plugins = pkgs.linkFarm "aoe-aggregate-plugins" { ${github} = packages.${github}; };
    "grants.json" = pkgs.writeText "aoe-plugin-grants.json" (builtins.toJSON githubGrant);
  };
  aliasedGrantsCatalog = pkgs.linkFarm "aoe-aliased-grants-catalog" {
    "plugins/${github}" = packages.${github};
    "./grants.json" = pkgs.writeText "aoe-plugin-grants.json" (builtins.toJSON githubGrant);
  };
  catalogWithUnlistedGrants = catalogWithoutGrants.overrideAttrs (previous: {
    buildCommand = previous.buildCommand + ''
      ln -s ${pkgs.writeText "aoe-plugin-grants.json" (builtins.toJSON githubGrant)} grants.json
    '';
  });
  catalogWithRewrittenGrants = pkgs.linkFarm "aoe-rewritten-grants-catalog" {
    "plugins/${github}" = packages.${github};
    "grants.json" = pkgs.writeTextFile {
      name = "aoe-plugin-grants.json";
      text = "{}";
      checkPhase = ''
        printf '%s' ${lib.escapeShellArg (builtins.toJSON githubGrant)} > "$target"
      '';
    };
  };
  withForwardedExecutable =
    wrap:
    (withCatalog catalogWithoutGrants).overrideAttrs (previous: {
      nativeBuildInputs = (previous.nativeBuildInputs or [ ]) ++ lib.optional wrap pkgs.makeBinaryWrapper;
      installPhase = previous.installPhase + ''
        chmod u+w "$out/bin"
        rm "$out/bin/aoe"
        ${if wrap then "makeBinaryWrapper" else "ln -s"} ${lib.getExe grantedByDefault} "$out/bin/aoe"
      '';
    });
  catalogWithUnselectedGrant = pkgs.linkFarm "aoe-unselected-grant-catalog" {
    "plugins/${github}" = packages.${github};
    "grants.json" = pkgs.writeText "aoe-plugin-grants.json" (
      builtins.toJSON {
        ${kanban} = packages.${kanban}.treeHash;
      }
    );
  };
  catalogVerification =
    name: package:
    pkgs.writeShellScript name
      (configFor {
        inherit package;
        pluginGrants = { };
      }).home.activation.aoeVerifyCatalog.data;
  ungrantedByOptionDefault = configure {
    enableWeb = true;
    pluginGrants = lib.mkOptionDefault { };
  };
  ungrantedSubset = configure {
    plugins = [ github ];
    pluginGrants = { };
  };
  explicitSubset = configure {
    plugins = [ github ];
    pluginGrants.${github} = packages.${github}.treeHash;
  };
  unselectedGrant = configure {
    plugins = [ github ];
    pluginGrants.${kanban} = packages.${kanban}.treeHash;
  };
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
          AOE_TEST_DEFAULT_CATALOG=${grantedByDefault.aoePluginCatalog} \
            PATH=${
              lib.makeBinPath [
                pkgs.which
                (pkgs.writeShellScriptBin "omp" "exit 0")
              ]
            }:$PATH \
            cargoWithProfile test --locked --package agent-of-empires --lib \
              default_catalog_preserves_omp_cli_and_native_replies -- --ignored
          cargoWithProfile test --locked --package agent-of-empires --package aoe-daemon-client --lib -- \
            nix_catalog_ plugin::discover::tests ownership_change_ plugin_settings_merge_tests \
            managed_worker_ managed_plugin_refusal plugin_failures_use_fixed_headers \
            nix_freebuf_ reconcile_plans_only_exactly_granted_nix_workers every_error_code_round_trips \
            local_plugin_jobs_pin_consent_and_preserve_dev_source plugin_manager::mouse_tests \
            lifecycle_jobs_start_and_stop_live_workers daemon_update_survives_tui_runtime_shutdown \
            plugin::host::tests::restart_worker plugin::host::tests::reconcile_ \
            stale_supervisor_keeps_its_slot_for_reconcile \
            settings_selectors_share_registry_snapshot_after_open_and_resync \
            settings_default_tool_round_trips_plugin_id_and_keeps_unavailable_default \
            settings_profile_agent_choices_follow_effective_command nix_catalog_details_explain_missing_grant \
            session_events_reach_only_the_published_copy_after_nix_fallback \
            same_manifest_update_is_reconciled_once \
            installed_selection_follows_nix_fallback_then_clamps_when_id_disappears \
            committed_disable_recovers_crashed_worker_during_another_restart \
            legacy_dev_install_unlinks_only_a_corroborated_entry \
            settings_publishes_manual_plugin_missing_from_registry_cache \
            settings_reports_conflicts_without_losing_other_edits \
            plugin_resync_invalidates_affected_editors_and_rebinds_unrelated_fields \
            update_check_uses_refreshed_embedded_registry discovery_uses_refreshed_embedded_registry \
            telemetry::plugins::tests server::plugin_status::tests \
            archive_persist_waits_for_an_in_flight_send \
            provider_call_endpoint_serves_only_active_declared_calls \
            list_agents_finds_cursor_only_as_cursor_agent \
            --test-threads=1
          cargoWithProfile test --locked --package agent-of-empires --test integration -- \
            plugin_install::sweep_notifies_then_respects_a_dismissal --exact
          runHook postCheck
        '';
      });
  web = package.aoeWebFrontend.overrideAttrs (previousAttrs: {
    pname = "${previousAttrs.pname}-test";
    buildPhase = ''
      runHook preBuild
      npm run test:unit -- \
        src/components/settings/PluginMarketplace.test.tsx \
        src/components/settings/__tests__/{PluginsSettings,PluginJobProgressModal}.test.tsx \
        src/components/plugin/__tests__/PluginPageView.test.tsx \
        src/lib/__tests__/pluginBridge.test.ts \
        src/lib/api.test.ts
      runHook postBuild
    '';
    installPhase = ''touch "$out"'';
  });
in
assert empty.aoePluginCatalog == null && empty.aoePlugins == { };
assert !(builtins.hasAttr ompExtensionPath (configFor { plugins = [ ]; }).home.file);
assert !(builtins.hasAttr ompExtensionPath (configFor { pluginGrants = { }; }).home.file);
assert
  !(builtins.hasAttr ompExtensionPath
    (configFor { package = withCatalog catalogWithOpaqueGrants; }).home.file
  );
assert
  !(builtins.hasAttr ompExtensionPath
    (configFor { package = withCatalog catalogWithRewrittenOmpGrant; }).home.file
  );
assert builtins.attrNames subset.aoePlugins == [ github ];
assert !(builtins.tryEval (toString unknown.aoePluginCatalog)).success;
assert !(builtins.tryEval (toString unselectedGrant.aoePluginCatalog)).success;
assert grantedByDefault.aoePluginCatalog.drvPath == explicitlyGranted.aoePluginCatalog.drvPath;
assert grantedByDefault.aoePluginCatalog.drvPath != ungranted.aoePluginCatalog.drvPath;
assert ungrantedByOptionDefault.aoePluginCatalog.drvPath == ungranted.aoePluginCatalog.drvPath;
assert
  !accepts {
    package = grantedByDefault;
    plugins = [ ];
  };
assert accepts {
  package = grantedByDefault.aoeUnwrapped;
  plugins = [ ];
};
assert !acceptsOptOut grantedByDefault;
assert !acceptsOptOut grantedByDefault.outPath;
assert acceptsOptOut ungranted;
assert acceptsOptOut ungrantedSubset;
assert acceptsOptOut (withCatalog catalogWithoutGrants);
assert !acceptsOptOut (withCatalog aliasedGrantsCatalog);
assert !acceptsOptOut (withCatalog catalogWithUnlistedGrants);
assert !acceptsOptOut (withCatalog catalogWithRewrittenGrants);
assert
  !accepts {
    package = withCatalog catalogWithUnselectedGrant;
    plugins = [ github ];
    pluginGrants.${kanban} = packages.${kanban}.treeHash;
  };
assert accepts {
  package = withCatalog aggregateCatalog;
  pluginGrants = githubGrant;
};
assert
  !accepts {
    package = withCatalog catalogWithUnselectedGrant;
    pluginGrants.${kanban} = packages.${kanban}.treeHash;
  };
assert
  !accepts {
    package = withCatalog aggregateCatalog;
    plugins = [ ];
    pluginGrants = githubGrant;
  };
assert acceptsOptOut grantedByDefault.aoeUnwrapped;
assert subset.aoePluginCatalog.drvPath == explicitSubset.aoePluginCatalog.drvPath;
assert package.aoeUnwrapped.drvPath == ungranted.aoeUnwrapped.drvPath;
assert package.aoePluginCatalog.drvPath != grantedByDefault.aoePluginCatalog.drvPath;
assert package.aoePluginCatalog.drvPath != ungranted.aoePluginCatalog.drvPath;
assert empty.aoeUnwrapped.drvPath == subset.aoeUnwrapped.drvPath;
assert empty.aoeUnwrapped.drvPath == (configure { }).aoeUnwrapped.drvPath;
{
  aoe-plugin-locks =
    let
      sources = pkgs.writeText "aoe-worker-sources.json" (
        builtins.toJSON (
          lib.genAttrs (
            [
              freebuf
              github
              "agent-of-empires.linear"
            ]
            ++ lib.optional (darwin == "darwin") "agent-of-empires.reminders"
          ) (id: "${packages.${id}.src}")
        )
      );
    in
    pkgs.runCommand "check-aoe-plugin-locks"
      {
        nativeBuildInputs = [ (import ../scripts/aoe-refresh-python.nix { inherit pkgs; }) ];
      }
      ''
        python3 - ${../scripts/aoe_plugin_dependencies.py} \
          ${../home-manager/modules/development/pins/aoe-plugins.json} ${sources} <<'PY'
        import json
        import runpy
        import sys
        from pathlib import Path

        helper, pins_file, sources_file = map(Path, sys.argv[1:])
        validate = runpy.run_path(str(helper))["check_lock_pins"]
        validate(json.loads(pins_file.read_bytes()), {
            key: Path(source) for key, source in json.loads(sources_file.read_bytes()).items()
        })
        PY
        touch "$out"
      '';
  aoe-plugins =
    pkgs.runCommand "check-aoe-plugins"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.tmux
        ];
      }
      ''
        ${catalogVerification "check-aoe-catalog-match" ungranted}
        for verify in ${catalogVerification "check-aoe-catalog-symlink-mismatch" (withForwardedExecutable false)} ${catalogVerification "check-aoe-catalog-wrapper-mismatch" (withForwardedExecutable true)}; do
          if "$verify" > catalog-error 2>&1; then
            echo "Activation accepted a catalog different from the one AoE reported" >&2
            exit 1
          fi
          grep -F "the plugin catalog reported by AoE does not match" catalog-error
        done

        export HOME="$TMPDIR/home"
        # Keep the canonical daemon socket path below the Darwin sockaddr_un limit.
        XDG_CONFIG_HOME=$(mktemp -d /tmp/aoe-config.XXXXXX)
        export XDG_CONFIG_HOME
        trap 'rm -rf -- "$XDG_CONFIG_HOME"' EXIT
        export XDG_DATA_HOME="$HOME/.local/share"
        export XDG_CACHE_HOME="$HOME/.cache"
        export XDG_RUNTIME_DIR="$TMPDIR/run"
        unset TMUX TMUX_PANE AOE_BIN AOE_TMUX AOE_TMUX_SOCKET AGENT_OF_EMPIRES_PROFILE
        mkdir -m 700 -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"
        python3 - ${lib.getExe package} ${package.aoePluginCatalog} ${expected} \
          ${inputs.agent-of-empires}/plugins/featured.toml ${darwin} ${../scripts/aoe_featured_version.py} <<'PY'
        import asyncio
        import http.client
        import json
        import os
        import runpy
        import shutil
        import socket
        import subprocess
        import sys
        import tempfile
        import textwrap
        import time
        import tomllib
        from pathlib import Path

        binary, catalog, expected_file, featured_file, platform, version_helper = sys.argv[1:]
        version_key = runpy.run_path(version_helper)["version_key"]
        catalog = Path(catalog)
        expected = json.loads(Path(expected_file).read_text())
        featured = tomllib.loads(Path(featured_file).read_text())["plugins"]
        if platform != "darwin":
            featured.pop("agent-of-empires.reminders")
        assert expected.keys() == featured.keys(), (expected.keys(), featured.keys())
        approved = {"${freebuf}", "${kanban}"}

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
            latest = max(versions, key=version_key)
            assert metadata == {
                "version": latest,
                "treeHash": versions[latest],
                "source": featured[plugin]["source"],
            }, (plugin, metadata)
            assert managed[plugin].split()[:3] == [plugin, latest, "featured"], managed[plugin]
            state = "enabled" if plugin in approved else "needs approval"
            assert managed[plugin].endswith(state), managed[plugin]
            root = catalog / "plugins" / plugin
            assert aoe("hash", str(root)).stdout.strip() == metadata["treeHash"], plugin
            info = aoe("info", plugin).stdout
            lines = {line.strip() for line in info.splitlines()}
            source = next(line.split(":", 1)[1].strip() for line in lines if line.startswith("source:"))
            assert Path(source).samefile(root), info
            grant = f'modules.development.aoe.pluginGrants."{plugin}" = "{metadata["treeHash"]}";'
            assert (grant in lines) == (plugin not in approved), info

        # Board and FreeBuf get a real host below.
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

        async def exchange(worker, name):
            async def receive():
                line = await worker.stdout.readline()
                assert line, "Worker closed stdout before completing its RPC"
                message = json.loads(line)
                assert message["jsonrpc"] == "2.0" and type(message["id"]) is int, message
                return message

            async def send(message):
                worker.stdin.write((json.dumps({"jsonrpc": "2.0", **message}) + "\n").encode())
                await worker.stdin.drain()

            async def request(method, params):
                message = await receive()
                assert (message["method"], message["params"]) == (method, params), message
                return message["id"]

            async def reply(id_, result):
                await send({"id": id_, "result": result})

            async def setting(key, value):
                await reply(await request("config.get", {"key": key}), {"value": value})

            if name == "cron":
                await setting("jobs", [])
            elif name == "reminders":
                # Startup checks run before suggestion discovery. Empty lists
                # and disabled sources avoid accessing macOS Reminders.
                await setting("suggestion_lists", "")
                await setting("suggestion_window_days", 7)
                await setting("suggestion_max_items", 25)
                report = await receive()
                assert report["method"] == "suggestions.checks.set", report
                assert {check["id"]: check["status"] for check in report["params"]["checks"]} == {
                    "remindctl": "ok", "lists": "fail",
                }, report
                await reply(report["id"], {"ok": True})
                await reply(await request("suggestions.sources", {}), {"sources": []})
                await reply(await request("suggestions.set", {"items": []}), {"ok": True})
            else:
                # Both workers service pane commands while waiting for config.
                # Select without a session to exercise dispatch without network access.
                first_key, value, next_key, method = {
                    "github": ("show_review_status", False, "show_ci_status", "github.select_pr"),
                    "linear": ("ui_refresh_secs", 0, "ignore_submodules", "linear.select_issue"),
                }[name]
                id_ = await request("config.get", {"key": first_key})
                await send({"id": 42, "method": method, "params": {}})
                response = await receive()
                assert response == {"jsonrpc": "2.0", "id": 42, "result": {"accepted": True}}, response
                await reply(id_, {"value": value})
                await setting(next_key, False)

        async def probe_worker(command, cwd, name):
            with tempfile.TemporaryFile() as log:
                worker = await asyncio.create_subprocess_exec(
                    *command, cwd=cwd, env=probe_env, stdin=asyncio.subprocess.PIPE,
                    stdout=asyncio.subprocess.PIPE, stderr=log,
                )
                try:
                    await asyncio.wait_for(exchange(worker, name), 5)
                    stdout, _ = await asyncio.wait_for(worker.communicate(), 10)
                    assert worker.returncode == 0, (worker.returncode, stdout)
                except Exception as error:
                    log.seek(0)
                    error.add_note(f"{command}: {log.read(8192).decode(errors='replace')}")
                    raise
                finally:
                    if worker.returncode is None:
                        worker.kill()
                        await asyncio.wait_for(worker.communicate(), 10)

        workers = ["cron", "github", "linear"]
        if platform == "darwin":
            workers.append("reminders")
        for name in workers:
            plugin = f"agent-of-empires.{name}"
            root = catalog / "plugins" / plugin
            manifest = tomllib.loads((root / "aoe-plugin.toml").read_text())
            command, *args = manifest["runtime"]["command"]
            asyncio.run(probe_worker([root / command, *args], root, name))
            print(f"{plugin}: packaged worker exchanged RPCs and exited on EOF")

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

        profile = "freebuf-smoke"
        app = Path(os.environ["XDG_CONFIG_HOME"]) / "agent-of-empires"
        (app / "profiles" / "default").mkdir(parents=True, exist_ok=True)
        (app / "profiles" / profile).mkdir()
        (app / "config.toml").write_text(
            'default_profile = "default"\n[updates]\nupdate_check_mode = "off"\n'
        )
        endpoint = app / "daemon/api.sock"
        assert len(os.fsencode(endpoint.resolve())) < 104, endpoint.resolve()

        project = Path(os.environ["TMPDIR"]) / "smoke-project"
        project.mkdir()
        provider = project.parent / "freebuff-state"
        provider_version = "0.2.36"
        chat_id = "smoke-chat"
        chat = provider / "projects" / project.name / "chats" / chat_id
        chat.mkdir(parents=True)
        (chat / "log.jsonl").write_text('{"msg":"Main prompt finished"}\n')
        (provider / "freebuff-metadata.json").write_text(json.dumps({"version": provider_version}))

        # Render the pinned FreeBuf dialog and record the actual key bytes received by the pane.
        pane = project.parent / "pane.py"
        pane.write_text(textwrap.dedent(r"""
            import os
            import signal
            import sys
            import tty
            from pathlib import Path

            tty.setraw(0)
            rows = [
                "╭─── Some questions for you ───╮",
                "│ Close ✕                     │",
                "│ ▼ 1. Which route?           │",
                "│ ○ First                     │",
                "│ ○ Second                    │",
                "╰─────────────────────────────╯",
            ]
            os.write(1, b"\x1b[?1l" + "\r\n".join(rows).encode())
            keys = bytearray()
            while keys.count(b"\r") < 2:
                keys.extend(os.read(0, 4096))
            result = Path(sys.argv[1])
            partial = result.with_suffix(".tmp")
            partial.write_bytes(keys)
            partial.rename(result)
            signal.pause()
        """), encoding="utf-8")
        received = project.parent / "keys"

        # Short absolute path for tmux itself. The daemon uses a relative -S
        # path so an unadapted worker cannot find the socket from its own cwd.
        with tempfile.TemporaryDirectory(prefix="af-", dir="/tmp") as work:
            socket_path = Path(work) / "s"
            env = dict(os.environ, AOE_TMUX_SOCKET=socket_path.name,
                       TMUX_TMPDIR=work, FREEBUFF_CONFIG_DIR=str(provider),
                       LC_ALL="en_US.UTF-8" if platform == "darwin" else "C.UTF-8")
            tmux = ["tmux", "-u", "-S", str(socket_path), "-f", "/dev/null"]
            log_path = project.parent / "aoe-daemon.log"
            hook = None
            with log_path.open("w") as log, subprocess.Popen(
                [binary, "--profile", profile, "serve", "--foreground", "--core-only"],
                cwd=work, env=env, stdout=log, stderr=subprocess.STDOUT,
            ) as daemon:
                def wait_for(description, ready):
                    deadline = time.monotonic() + 25
                    while time.monotonic() < deadline and daemon.poll() is None:
                        try:
                            result = ready()
                            if result:
                                return result
                        except (ConnectionError, FileNotFoundError, TimeoutError):
                            pass
                        time.sleep(0.1)
                    worker_logs = (app / "plugin-workers").glob("*${freebuf}*.log")
                    raise AssertionError((description, log_path.read_text(),
                                          [log.read_text() for log in worker_logs]))

                def board_ready():
                    snapshot = get(endpoint, "/api/plugins/ui-state")
                    return snapshot if any(
                        entry["plugin_id"] == "${kanban}" and entry["slot"] == "page"
                        and entry["id"] == "board" for entry in snapshot["entries"]
                    ) else None

                try:
                    snapshot = wait_for("Board did not publish its page", board_ready)
                    assert all(entry["plugin_id"] == "${kanban}" for entry in snapshot["entries"]), snapshot
                    views = {plugin["id"]: plugin for plugin in get(endpoint, "/api/plugins")["plugins"]}
                    assert {key for key in expected if views[key]["granted"]} == approved, views
                    for key, metadata in expected.items():
                        assert views[key].get("nix_grant_hash") == (
                            None if key in approved else metadata["treeHash"]
                        ), views[key]
                    print("AoE daemon: approved Board published its state; exact grants are active")

                    title = "FreeBufSmoke"
                    added = subprocess.run(
                        [binary, "--no-autostart", "--profile", profile, "add", str(project),
                         "--title", title, "--tool", "freebuff", "--terminal-view"],
                        cwd=work, env=env, stdin=subprocess.DEVNULL,
                        capture_output=True, text=True, timeout=10,
                    )
                    assert added.returncode == 0, (added.stdout, added.stderr)
                    [session_id] = [line.split()[1] for line in added.stdout.splitlines()
                                    if line.strip().startswith("ID:")]
                    hook = Path(f"/tmp/aoe-hooks-{os.geteuid()}") / session_id
                    subprocess.run(
                        [*tmux, "new-session", "-d", "-s", f"aoe_{title}_{session_id[:8]}",
                         "-x", "80", "-y", "24", sys.executable, str(pane), str(received)],
                        env=env, check=True, timeout=10,
                    )

                    report_path = hook / "integration-${freebuf}.json"
                    def captured_prompt():
                        report = json.loads(report_path.read_text())
                        return report if report["prompt"] is not None else None

                    report = wait_for("FreeBuf did not capture the pane dialog", captured_prompt)
                    assert report["instance_id"] == session_id and report["status"] == "waiting", report
                    assert report["provider_version"] == provider_version, report
                    assert report["provider_session_id"] == chat_id, report
                    prompt = report["prompt"]
                    assert prompt["kind"] == "question" and prompt["title"] == "Which route?", prompt
                    [question] = prompt["questions"]
                    assert [option["label"] for option in question["options"]] == ["First", "Second"], prompt

                    # Quick replies cross the public provider sidecar protocol. Publish
                    # the same way as the host: atomically, 0600, bound to this prompt.
                    reply_path = hook / "integration-${freebuf}.reply.json"
                    reply = {key: report[key] for key in
                             ("schema_version", "instance_id", "provider_session_id", "writer_pid", "revision")}
                    reply.update({
                        "prompt_id": prompt["id"],
                        "response_id": "00000000-0000-4000-8000-000000000001",
                        "response": {"kind": "question", "answers": [
                            {"id": question["id"], "selected_options": ["Second"]},
                        ]},
                    })
                    partial = reply_path.with_suffix(".tmp")
                    partial.write_text(json.dumps(reply))
                    partial.chmod(0o600)
                    partial.rename(reply_path)

                    keys = wait_for("FreeBuf did not deliver and consume the reply",
                                    lambda: received.read_bytes() if not reply_path.exists() else None)
                    assert keys == b"\x1b[A\x1b[B\x1b[D\x1b[B\x1b[B\r\r", keys
                    print("AoE daemon: approved FreeBuf captured the dialog and answered in the isolated pane")
                finally:
                    if daemon.poll() is None:
                        daemon.terminate()
                        try:
                            daemon.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            daemon.kill()
                            daemon.wait()
                    if socket_path.exists():
                        subprocess.run([*tmux, "kill-server"], env=env, timeout=10)
                    if hook is not None and hook.exists():
                        shutil.rmtree(hook)
        PY
        touch "$out"
      '';
  aoe-omp-extension =
    pkgs.runCommand "check-aoe-omp-extension" { nativeBuildInputs = [ pkgs.coreutils ]; }
      ''
        export HOME="$TMPDIR/home"
        export XDG_CONFIG_HOME="$HOME/.config"
        export XDG_DATA_HOME="$HOME/.local/share"
        export XDG_CACHE_HOME="$HOME/.cache"
        export XDG_STATE_HOME="$HOME/.local/state"
        export AOE_INSTANCE_ID=omp-check
        export AOE_SESSION_SOURCE=39bb6788-8e44-4df2-8ebf-dcb2552dc476
        export AOE_INTEGRATION_DIR="$TMPDIR/integration/omp-check"
        extension="$HOME/.omp/agent/extensions/agent-of-empires-omp"
        staged="$TMPDIR/host/agent-of-empires-omp"
        mkdir -p "$staged" "$(dirname "$extension")"
        cp ${ompExtension} "$staged/index.ts"
        cp ${ompCompanion} "$staged/companion.ts"
        cp -R "$staged" "$extension"
        rm -r "$staged"
        export AOE_TEST_EXTENSION="$extension/index.ts"
        cat > capture.ts <<'TS'
        import assert from "node:assert/strict";
        import { readFile } from "node:fs/promises";
        import { join } from "node:path";
        import { createAgentSession, SessionManager } from "@oh-my-pi/pi-coding-agent";
        import { importExtensionModule } from "@oh-my-pi/pi-coding-agent/extensibility/extensions/loader";
        import { initializeExtensions } from "@oh-my-pi/pi-coding-agent/modes/runtime-init";

        export default function (pi) {
          pi.on("session_start", async (_event, ctx) => {
            const dir = process.env.AOE_INTEGRATION_DIR;
            const launch = process.env.AOE_SESSION_SOURCE;
            const snapshotPath = join(dir, "integration-agent-of-empires.omp.json");
            const sessionPath = join(dir, `session_id.''${launch}`);
            try {
              if (process.env.AOE_TEST_MANUAL_COMPANION === "1") {
                assert.equal(await Bun.file(snapshotPath).exists(), false);
                assert.equal(await Bun.file(sessionPath).exists(), false);
                console.log("OMP_SINGLE_COMPANION_OK");
                return;
              }

              const sessionId = ctx.sessionManager.getSessionId();
              const originalSnapshot = await readFile(snapshotPath, "utf8");
              const snapshot = JSON.parse(originalSnapshot);
              assert.equal(await readFile(sessionPath, "utf8"), sessionId);
              assert.equal(snapshot.provider_session_id, sessionId);
              assert.equal(snapshot.launch_id, launch);
              assert.equal(snapshot.writer_pid, process.pid);

              // Rebind the prepared factory to a real OMP child session without making a model request.
              const prepared = await importExtensionModule(process.env.AOE_TEST_EXTENSION, ctx.cwd);
              assert.equal(prepared.error, null);
              const { session: child } = await createAgentSession({
                cwd: ctx.cwd,
                model: ctx.model,
                sessionManager: SessionManager.inMemory(ctx.cwd),
                parentTaskPrefix: "aoe-check",
                parentAgentId: ctx.agent.id,
                taskDepth: 1,
                preloadedPreparedExtensions: [prepared],
                enableMCP: false,
                enableLsp: false,
                skipPythonPreflight: true,
              });
              const assertParentSidecars = async () => {
                assert.equal(await readFile(sessionPath, "utf8"), sessionId);
                assert.equal(await readFile(snapshotPath, "utf8"), originalSnapshot);
              };
              try {
                assert.equal(child.extensionRunner.createContext().agent.kind, "sub");
                assert.notEqual(child.sessionManager.getSessionId(), sessionId);
                const errors = [];
                await initializeExtensions(child, {
                  reportSendError: (_action, error) => errors.push(error),
                  reportRuntimeError: error => errors.push(error),
                });
                assert.deepEqual(errors, []);
                await assertParentSidecars();
              } finally {
                await child.dispose();
              }
              await assertParentSidecars();
              console.log("OMP_CAPTURE_AND_CHILD_OK");
            } finally {
              ctx.shutdown();
            }
          });
        }
        TS
        run_omp() {
          timeout 20 ${lib.getExe omp} --model openai/gpt-5.2 --mode rpc \
            --extension "$PWD/capture.ts" </dev/null >capture.log 2>&1 || { cat capture.log; exit 1; }
        }
        run_omp
        grep -Fx OMP_CAPTURE_AND_CHILD_OK capture.log || { cat capture.log; exit 1; }

        registry="$HOME/.omp/plugins"
        manual="$registry/node_modules/@agent-of-empires/omp-integration"
        mkdir -p "$manual"
        cat > "$manual/index.ts" <<'TS'
        export default function (pi) {
          pi.on("session_start", () => console.log("OMP_MANUAL_OK"));
        }
        TS
        for version in 0.7.0 0.6.0; do
          printf '{"dependencies":{"@agent-of-empires/omp-integration":"%s"}}\n' "$version" > "$registry/package.json"
          printf '{"name":"@agent-of-empires/omp-integration","version":"%s","omp":{"extensions":["./index.ts"]}}\n' "$version" > "$manual/package.json"
          export AOE_INTEGRATION_DIR="$TMPDIR/integration/manual-$version"
          AOE_TEST_MANUAL_COMPANION=1 run_omp
          grep -Fx OMP_MANUAL_OK capture.log || { cat capture.log; exit 1; }
          grep -Fx OMP_SINGLE_COMPANION_OK capture.log || { cat capture.log; exit 1; }
          if [ "$version" = 0.6.0 ]; then
            grep -F 'Install version 0.7.0 or later with an OMP extension entry, or remove the manual plugin' capture.log \
              || { cat capture.log; exit 1; }
          else
            if grep -F 'cannot provide launch identity' capture.log; then exit 1; fi
          fi
        done
        touch "$out"
      '';
  aoe-plugins-rust = rust;
  aoe-plugins-web = web;
}
