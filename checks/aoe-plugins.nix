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
  accepts = settings: (builtins.tryEval (configFor settings).home.activationPackage.drvPath).success;
  acceptsOptOut =
    package:
    accepts {
      inherit package;
      pluginGrants = { };
    };
  desks = "agent-of-empires.desks";
  freebuf = "agent-of-empires.aoe-freebuf";
  github = "agent-of-empires.github";
  kanban = "agent-of-empires.kanban";
  packages = (configure { }).aoePlugins;
  package = configure {
    enableWeb = true;
    pluginGrants = {
      ${desks} = packages.${desks}.treeHash;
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
  ompId = "agent-of-empires.omp";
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
        nativeBuildInputs = previousAttrs.nativeBuildInputs ++ [
          pkgs.tmux
          pkgs.nodejs-slim_22
        ];
        # The HTTP client and native wake push tests use loopback listeners.
        __darwinAllowLocalNetworking = pkgs.stdenv.hostPlatform.isDarwin;
        checkPhase = ''
          runHook preCheck
          AOE_TEST_DEFAULT_CATALOG=${grantedByDefault.aoePluginCatalog} \
            AOE_TEST_WITHOUT_OMP_CATALOG=${subset.aoePluginCatalog} \
            PATH=${
              lib.makeBinPath [
                pkgs.which
                (pkgs.writeShellScriptBin "omp" "exit 0")
              ]
            }:$PATH \
            cargoWithProfile test --locked --package agent-of-empires --lib \
              omp_catalog_ -- --ignored
          cargoWithProfile test --locked --package agent-of-empires --package aoe-core --package aoe-daemon-client --lib -- \
            nix_catalog_ plugin::discover::tests ownership_change_ plugin_settings_merge_tests \
            session::idle_reap::tests::a_live_pane_without_detection_is_never_an_idle_candidate \
            session::instance::flags::tests::test_has_recent_activity_ \
            external_plugins_load_in_id_order_regardless_of_dir_order external_duplicate_ids_prefer_canonical_dir \
            acp::adapters::tests::uninstall_sweep_ acp::adapters::tests::sweep_ \
            a_plugin_install_succeeds_and_upgrades_on_a_lock_change \
            managed_worker_ managed_plugin_refusal plugin_failures_use_fixed_headers \
            nix_freebuf_ reconcile_plans_only_exactly_granted_nix_workers every_error_code_round_trips \
            local_plugin_jobs_pin_consent_and_preserve_dev_source plugin_manager::mouse_tests \
            lifecycle_jobs_start_and_stop_live_workers daemon_update_survives_tui_runtime_shutdown \
            plugin::host::tests::restart_worker plugin::host::tests::reconcile_ \
            a_worker_that_keeps_exiting_waits_the_grace_after_each_exit \
            a_worker_edited_since_its_approval_is_not_launched \
            stale_supervisor_keeps_its_slot_for_reconcile \
            settings_selectors_share_registry_snapshot_after_open_and_resync \
            settings_default_tool_round_trips_plugin_id_and_keeps_unavailable_default \
            settings_profile_agent_choices_follow_effective_command \
            session_events_reach_only_the_published_copy_after_nix_fallback \
            same_manifest_update_is_reconciled_once \
            plugin::page_terminal::tests::a_view_runs_only_for_an_approved_plugin_and_ends_with_it \
            a_plugin_gets_a_link_only_once_its_view_is_open \
            a_blocked_terminal_open_settles_before_the_latest_selected_link_dispatches \
            terminal_links_stay_ordered_when_the_first_caller_disconnects \
            an_updated_plugin_gets_no_link_of_before_and_its_new_worker_another_name \
            only_the_search_producer_can_receive_its_result_after_worker_replacement \
            search_frame_calls_do_not_retarget_after_a_worker_restart \
            a_frame_without_the_token_cookie_loads_its_page_once_through_a_ticket \
            installed_selection_follows_nix_fallback_then_clamps_when_id_disappears \
            committed_disable_recovers_crashed_worker_during_another_restart \
            legacy_dev_install_unlinks_only_a_corroborated_entry \
            settings_publishes_manual_plugin_missing_from_registry_cache \
            settings_reports_conflicts_without_losing_other_edits \
            update_check_uses_refreshed_embedded_registry discovery_uses_refreshed_embedded_registry \
            telemetry::plugins::tests server::plugin_status::tests \
            provider_call_endpoint_serves_only_active_declared_calls \
            a_search_asks_the_plugin_of_a_page_that_is_shown \
            cli_command_selects_structured_identity_even_when_the_fqid_collides \
            cli_command_refusals_do_not_queue_worker_frames \
            stale_cli_selection_does_not_queue_to_a_matching_live_worker \
            writer_refuses_a_cli_request_disabled_after_enqueue \
            writer_refuses_a_waiting_request_replaced_after_enqueue \
            writer_refuses_search_calls_after_worker_respawn \
            writer_skips_an_expired_request_still_registered_by_its_caller \
            bundle_plugin_job_holds_admission_and_settles_after_disconnect \
            cityhall_preserves_only_an_active_nix_plugin_for_an_unpinned_source \
            a_non_featured_source_needs_a_full_commit_in_its_ref \
            a_login_that_ends_closes_a_stream_but_not_the_publication_it_waits_for \
            blocked_agent_refuses_input_until_the_dialog_clears \
            delivery_rechecks_login_and_generation_after_the_recipient_snapshot \
            a_new_pid_is_not_published_if_the_old_address_cannot_be_removed \
            queued_session_wakes_keep_their_order_across_a_status_clear \
            an_incompatible_runner_refusal_retains_its_owner_without_admitting_attach \
            upstream_v9_attach_cannot_use_the_patched_runner \
            pending_and_fired_wakeups_follow_the_latest_schedule \
            migrated_prompts_only_block_wakes_they_could_already_have_consumed \
            unreadable_prompts_do_not_mask_a_valid_wake_signal \
            native_wake_without_push_order_consumes_the_schedule \
            a_native_prompt_received_before_its_deadline_does_not_consume_the_wake \
            intermediate_native_wake_migration_preserves_malformed_qualifications \
            an_unreserved_clear_blocks_a_queued_expo_wake_and_its_retry \
            a_clear_blocks_a_web_wake_waiting_for_its_subscription \
            native_wake_push_uses_the_first_live_signal_and_respects_a_newer_clear \
            concurrent_initial_submissions_are_ordered_per_tag_and_phone \
            queued_initial_submission_rechecks_the_login \
            queued_initial_expo_submission_respects_a_new_mute \
            queued_expo_plugin_submissions_do_not_exhaust_the_phone_budget \
            an_older_message_does_not_follow_a_newer_one_about_the_same_thing \
            a_second_try_goes_only_to_a_signed_in_phone_while_it_may \
            a_wakeup_outlives_the_clear_of_the_status_notification_it_replaces \
            a_status_notification_is_remembered_and_withdrawn_only_where_it_was_sent \
            a_trashed_session_takes_its_notifications_along \
            deferred_session_pushes_keep_source_order_after_reservation_failure \
            session_push_sequence_survives_restart_after_clock_rollback \
            session_push_sequence_preserves_pending_order_after_cold_and_rollover_failures \
            due_status_push_retries_after_sequence_reservation_failure \
            sandbox_login_push_retries_only_an_active_episode_after_reservation_failure \
            a_burst_of_holds_before_the_consumer_drains_loses_no_notice \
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
        src/components/command-palette/__tests__/CommandPalette.test.tsx \
        src/components/settings/__tests__/PluginsSettings.test.tsx \
        src/components/settings/installedPlugins.test.ts \
        src/components/plugin/__tests__/PluginPageView.test.tsx \
        src/lib/__tests__/pluginBridge.test.ts \
        src/lib/api.test.ts \
        src/__tests__/sw.test.ts
      runHook postBuild
    '';
    installPhase = ''touch "$out"'';
  });
in
assert empty.aoePluginCatalog == null && empty.aoePlugins == { };
assert grantedByDefault.aoePluginCatalog.entries ? "plugins/${ompId}";
assert
  (builtins.fromJSON grantedByDefault.aoePluginCatalog.entries."grants.json".text).${ompId}
  == grantedByDefault.aoePlugins.${ompId}.treeHash;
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
              "agent-of-empires.desks"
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
          ${inputs.agent-of-empires}/plugins/featured.toml ${darwin} ${../scripts/aoe_featured_version.py} \
          ${../home-manager/modules/development/pins/aoe-plugins.json} <<'PY'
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

        binary, catalog, expected_file, featured_file, platform, version_helper, pins_file = sys.argv[1:]
        version_utils = runpy.run_path(version_helper)
        featured_version = version_utils["featured_version"]
        held_pin_version = version_utils["held_pin_version"]
        pins = json.loads(Path(pins_file).read_text())["plugins"]
        catalog = Path(catalog)
        expected = json.loads(Path(expected_file).read_text())
        featured = tomllib.loads(Path(featured_file).read_text())["plugins"]
        if platform != "darwin":
            featured.pop("agent-of-empires.reminders")
        assert expected.keys() == featured.keys(), (expected.keys(), featured.keys())
        for plugin, metadata in expected.items():
            versions = featured[plugin]["versions"]
            pin = pins[plugin]
            version = featured_version(versions, held_pin_version(plugin, pin))
            assert metadata == {
                "version": version,
                "treeHash": versions[version],
                "source": featured[plugin]["source"],
            }, (plugin, metadata)

        approved = {"${desks}", "${freebuf}", "${kanban}"}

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
            assert managed[plugin].split()[:3] == [plugin, metadata["version"], "featured"], managed[plugin]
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
            manifest = tomllib.loads((root / "aoe-plugin.toml").read_text())
            extension_sources = [
                entry["source"]
                for integration in manifest.get("agent_integrations", [])
                for entry in integration.get("extension", {}).get("files", [])
            ]
            if plugin == "${ompId}":
                assert extension_sources, manifest
            for source_file in extension_sources:
                assert (root / source_file).is_file(), (plugin, source_file)

        # Board, Desks and FreeBuf get a real host below.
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
                assert message["jsonrpc"] == "2.0" and type(message["id"]) in (int, str), message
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
            elif name == "desks":
                published = set()
                while len(published) < 2:
                    message = await receive()
                    assert message["method"] == "ui.state.set", message
                    published.add((message["params"]["slot"], message["params"]["id"]))
                    await reply(message["id"], {"ok": True})
                assert published == {("page", "desks"), ("home-pane", "desk")}, published
            elif name == "reminders":
                # Startup checks run before suggestion discovery. Empty lists
                # and disabled sources avoid accessing macOS Reminders.
                await setting("suggestion_lists", "")
                await setting("suggestion_undated_lists", "")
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
                if name == "github":
                    await setting("owner_accounts", [])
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

        workers = ["cron", "desks", "github", "linear"]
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

        # Mirrors rewrite_catalog_integration_commands in src/plugin/nix_catalog.rs.
        desks_root = catalog / "plugins/agent-of-empires.desks"
        desks_manifest = tomllib.loads((desks_root / "aoe-plugin.toml").read_text())
        desks_page = next(
            entry for entry in desks_manifest["ui"]
            if entry["slot"] == "page" and entry["id"] == "desks"
        )
        terminal_program, *terminal_args = desks_page["terminal"]
        desks_command = desks_manifest["agent_integrations"][0]["command"]
        assert 'for d in "$XDG_CONFIG_HOME/agent-of-empires"' in desks_command, desks_command
        assert "plugins/agent-of-empires.desks/" in desks_command, desks_command
        sq = chr(39)
        escaped_catalog = (
            str(catalog)
            .replace("\\", "\\\\")
            .replace('"', '\\"')
            .replace("$", "\\$")
            .replace("`", "\\`")
            .replace(sq, sq + "\\" + sq + sq)
        )
        desks_rewritten = desks_command.replace("for d in ", f'for d in "{escaped_catalog}" ', 1)
        for label, argv in (
            ("desk-terminal page", [str(desks_root / terminal_program), *terminal_args]),
            ("desk-terminal catalog integration", ["/bin/sh", "-c", desks_rewritten]),
        ):
            with tempfile.TemporaryDirectory() as home:
                env = dict(probe_env, HOME=home, XDG_CONFIG_HOME=home)
                if label.endswith("integration"):
                    env["PATH"] = "/bin"
                completed = subprocess.run(
                    argv,
                    cwd=home,
                    env=env,
                    stdin=subprocess.DEVNULL,
                    capture_output=True,
                    text=True,
                    timeout=15,
                )
                combined = completed.stdout + completed.stderr
                assert completed.returncode == 1, (label, completed.returncode, combined)
                assert "needs a terminal" in combined, (label, combined)
                assert "not installed" not in combined, (label, combined)

        class UnixConnection(http.client.HTTPConnection):
            def __init__(self, path):
                super().__init__("localhost", timeout=1)
                self.path = path

            def connect(self):
                self.sock = socket.socket(socket.AF_UNIX)
                self.sock.settimeout(self.timeout)
                self.sock.connect(str(self.path))

        def request(path, route, payload=None):
            connection = UnixConnection(path)
            try:
                if payload is None:
                    connection.request("GET", route)
                else:
                    connection.request("POST", route, json.dumps(payload),
                                       {"Content-Type": "application/json"})
                response = connection.getresponse()
                data = response.read()
                assert response.status == 200, (route, response.status, data)
                return json.loads(data)
            finally:
                connection.close()

        profile = "freebuf-smoke"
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

        def rpc_smoke(work, with_xdg):
            env = dict(os.environ, TMUX_TMPDIR=work, FREEBUFF_CONFIG_DIR=str(provider),
                       LC_ALL="en_US.UTF-8" if platform == "darwin" else "C.UTF-8")
            daemon_data = Path(work).resolve() / "daemon desks"
            if with_xdg:
                config_home = Path(env["XDG_CONFIG_HOME"])
                expected_bin = Path(binary).resolve()
                # Workers start in the plugin tree, not the daemon or pane directory.
                env["DESK_DATA_DIR"] = os.path.relpath(daemon_data, desks_root.resolve())
            else:
                env.pop("XDG_CONFIG_HOME")
                env.pop("DESK_DATA_DIR", None)
                env["HOME"] = work
                config_home = Path(work) / ".config"
                expected_bin = Path(work) / "aoe override"
                env["AOE_BIN"] = str(expected_bin)

            app = config_home / "agent-of-empires"
            (app / "profiles" / "default").mkdir(parents=True, exist_ok=True)
            (app / "profiles" / profile).mkdir()
            (app / "config.toml").write_text(
                'default_profile = "default"\n[updates]\nupdate_check_mode = "off"\n'
            )
            endpoint = app / "daemon/api.sock"
            assert len(os.fsencode(endpoint.resolve())) < 104, endpoint.resolve()

            # Only the relative -S path fits in sockaddr_un. AoE resolves it from
            # the app directory, not the daemon or worker cwd.
            socket_path = app.resolve() / ("s" * (120 - len(os.fsencode(app.resolve()))))
            assert len(os.fsencode(socket_path)) == 121, socket_path
            env["AOE_TMUX_SOCKET"] = socket_path.name
            if not with_xdg:
                # The actual child must see neither stale override. Use the existing
                # AOE_BIN seam to run Desks' own attach check and signed action there.
                probe_result = Path(work) / "desks probe"
                expected_bin.write_text(f"#!{sys.executable}\n" + textwrap.dedent(f"""\
                    import json
                    import os
                    import sys
                    from pathlib import Path

                    assert "XDG_CONFIG_HOME" not in os.environ
                    assert "DESK_DATA_DIR" not in os.environ
                    binary = {binary!r}
                    result = Path({str(probe_result)!r})
                    if sys.argv[1:5] != ["plugin", "call", "${desks}", "desks.view"] or result.exists():
                        os.execv(binary, [binary, *sys.argv[1:]])

                    sys.path.insert(0, {str(desks_root)!r})
                    from desk_terminal import aoe

                    os.environ["AOE_BIN"] = binary
                    output = aoe.aoe(*sys.argv[1:])
                    if json.loads(output).get("ok"):
                        assert os.environ["TMUX"].split(",", 1)[0] == {socket_path.name!r}
                        attach = aoe.attach("missing")
                        action = aoe.act(dict(method="desk.rename", desk="missing"))
                        result.write_text(json.dumps([attach, action]))
                    sys.stdout.write(output)
                """))
                expected_bin.chmod(0o700)
            assert shutil.which("aoe", path=env["PATH"]) is None, env["PATH"]
            tmux = ["tmux", "-u", "-S", socket_path.name, "-f", "/dev/null"]
            stale_config = Path(work) / "tmux config"
            stale_config.mkdir()
            stale_home = Path(work) / "tmux home"
            stale_home.mkdir()
            stale_data = Path(work) / "tmux desks"
            server_env = dict(env, HOME=str(stale_home), XDG_CONFIG_HOME=str(stale_config),
                              AOE_BIN=str(Path(work) / "stale-aoe"), DESK_DATA_DIR=str(stale_data))
            subprocess.run([*tmux, "new-session", "-d", "-s", "seed", "sleep", "300"],
                           cwd=app, env=server_env, check=True, timeout=10)
            log_path = Path(work) / "aoe-daemon.log"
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
                    worker_logs = (app / "plugin-workers").glob("*.log")
                    raise AssertionError((description, log_path.read_text(),
                                          [log.read_text() for log in worker_logs]))

                def board_ready():
                    snapshot = request(endpoint, "/api/plugins/ui-state")
                    return snapshot if any(
                        entry["plugin_id"] == "${kanban}" and entry["slot"] == "page"
                        and entry["id"] == "board" for entry in snapshot["entries"]
                    ) else None

                try:
                    snapshot = wait_for("Board did not publish its page", board_ready)
                    # Use the daemon's real view RPC with an existing tmux server. The
                    # page must reach its worker rather than the server's stale config root.
                    def tmux_output(*args):
                        return subprocess.check_output([*tmux, *args], cwd=app, env=env,
                                                       text=True, timeout=10).strip()

                    tmux_path = tmux_output("show-environment", "-g", "PATH")
                    assert tmux_path.startswith("PATH="), tmux_path
                    assert shutil.which("aoe", path=tmux_path[len("PATH="):]) is None, tmux_path
                    assert tmux_output("show-environment", "-g", "XDG_CONFIG_HOME") == (
                        f"XDG_CONFIG_HOME={stale_config}"
                    )
                    assert tmux_output("show-environment", "-g", "HOME") == f"HOME={stale_home}"
                    assert tmux_output("show-environment", "-g", "DESK_DATA_DIR") == (
                        f"DESK_DATA_DIR={stale_data}"
                    )
                    view = request(endpoint, "/api/plugins/${desks}/pages/desks/terminal",
                                   {"size": {"cols": 100, "rows": 24}})
                    assert view["status"] == "created", view
                    target = f'={view["tmux_session"]}'
                    assert tmux_output("show-environment", "-t", target, "AOE_BIN") == (
                        f"AOE_BIN={expected_bin}"
                    ), view
                    assert tmux_output("show-environment", "-t", target, "HOME") == (
                        f'HOME={env["HOME"]}'
                    ), view

                    def rendered_desks():
                        screen = tmux_output("capture-pane", "-p", "-t", f"{target}:")
                        return screen if "Choose your desks" in screen else None

                    wait_for("Desks did not render the worker's view", rendered_desks)
                    if with_xdg:
                        name, _, value = tmux_output(
                            "show-environment", "-t", target, "DESK_DATA_DIR"
                        ).partition("=")
                        assert name == "DESK_DATA_DIR" and Path(value).is_absolute(), (name, value)
                        assert Path(value).resolve() == daemon_data, value
                        assert (daemon_data / "terminal.key").is_file(), daemon_data
                    else:
                        assert json.loads(probe_result.read_text()) == [
                            "Press Ctrl+Q and then Tab for full screen first",
                            ["Nothing sent: that desk is gone.", ""],
                        ]
                    mode = "set" if with_xdg else "unset"
                    print(f"AoE daemon: Desks rendered with daemon XDG_CONFIG_HOME and "
                          f"DESK_DATA_DIR {mode} and no aoe on PATH")
                    if not with_xdg:
                        return

                    assert all(entry["plugin_id"] in {"${desks}", "${kanban}"}
                               for entry in snapshot["entries"]), snapshot
                    views = {plugin["id"]: plugin for plugin in request(endpoint, "/api/plugins")["plugins"]}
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
                        cwd=app, env=env, check=True, timeout=10,
                    )
                    subprocess.run([*tmux, "list-sessions"], cwd=app, env=env,
                                   check=True, capture_output=True, timeout=10)
                    absolute = subprocess.run(
                        ["tmux", "-S", str(socket_path), "list-sessions"],
                        cwd=app, env=env, capture_output=True, timeout=10,
                    )
                    assert absolute.returncode != 0, absolute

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
                        subprocess.run([*tmux, "kill-server"], cwd=app, env=env, timeout=10)
                    if hook is not None and hook.exists():
                        shutil.rmtree(hook)

        for with_xdg in (True, False):
            with tempfile.TemporaryDirectory(prefix="af-", dir="/tmp") as work:
                rpc_smoke(work, with_xdg)
        PY
        touch "$out"
      '';
  aoe-plugins-rust = rust;
  aoe-plugins-web = web;
}
