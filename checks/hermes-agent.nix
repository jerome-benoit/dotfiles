{
  pkgs,
  home-manager,
  inputs,
}:
let
  lib = import "${home-manager}/modules/lib/stdlib-extended.nix" pkgs.lib;
  fixtureHome = "/home/hermes-check";
  plugin = "${inputs.hermes-labs-plugins}/github-copilot";
  mkConfiguration =
    selectedPkgs:
    home-manager.lib.homeManagerConfiguration {
      pkgs = selectedPkgs;
      extraSpecialArgs = { inherit inputs; };
      modules = [
        inputs.hermes-agent.homeManagerModules.default
        inputs.sops-nix.homeManagerModules.sops
        ../home-manager/modules/core/lib.nix
        ../home-manager/modules/core/sops.nix
        ../home-manager/modules/development/hermes-agent.nix
        ../home-manager/modules/shell/mise.nix
        ({ lib, ... }: {
          options = {
            modules.core.gpu.acceleration = lib.mkOption {
              type = lib.types.str;
              default = "none";
            };
          };
          config = {
            home = {
              username = "hermes-check";
              homeDirectory = fixtureHome;
              stateVersion = "26.05";
            };
            modules.development.hermesAgent = {
              enable = true;
              plugins.github-copilot = plugin;
            };
            sops.secrets.hermes-env.path = "${fixtureHome}/secret.env";
          };
        })
      ];
    };
  configuration = mkConfiguration pkgs;
  dashboard =
    configuration.config.services.hermes-agent.package.hermesWeb.overrideAttrs
      (previousAttrs: {
        pname = "${previousAttrs.pname}-test";
        patches = (previousAttrs.patches or [ ]) ++ [ ../patches/hermes-agent-prune-dashboard-tests.patch ];
        # The dashboard's production source filters test files and omits the Vitest runner helper.
        prePatch = (previousAttrs.prePatch or "") + ''
          install -Dm644 ${inputs.hermes-agent}/web/src/pages/SessionsPage.test.tsx web/src/pages/SessionsPage.test.tsx
          install -Dm644 ${inputs.hermes-agent}/scripts/vitest-worker-slots.mjs scripts/vitest-worker-slots.mjs
        '';
        buildPhase = ''
          runHook preBuild
          pnpm --dir web test src/pages/SessionsPage.test.tsx --maxWorkers=1
          runHook postBuild
        '';
        installPhase = ''touch "$out"'';
      });
  evaluate = settings: configuration.extendModules { modules = [ settings ]; };
  accepts = settings: (builtins.tryEval (evaluate settings).activationPackage.drvPath).success;
  externalHomes = [
    "/srv/hermes"
    "${fixtureHome}-other/.hermes"
    "${fixtureHome}/../outside"
  ];
  nonCanonicalHomes = [
    ""
    "relative-hermes"
    "${fixtureHome}/.hermes/"
    "${fixtureHome}/./.hermes"
    "${fixtureHome}//.hermes"
    "${fixtureHome}/cache/../.hermes"
    "/home//hermes-check/.hermes"
  ];
  check = label: condition: lib.assertMsg condition "Hermes plugin regression: ${label}";
  # Run only the generated state/link fragments, never Home Manager activation or services.
  # An explicit config file avoids building the Hermes Python closure for this shell regression.
  smokeRoot = "/__hermes_activation_check__";
  smokeHome = "${smokeRoot}/home with spaces";
  smokeConfiguration = evaluate {
    home.homeDirectory = lib.mkForce smokeHome;
    modules.development.hermesAgent = {
      enableGateway = true;
      enableDashboard = true;
    };
    services.hermes-agent = {
      hermesHome = "${smokeHome}/custom hermes";
      workingDirectory = "${smokeHome}/working directory";
      configFile = pkgs.writeText "hermes-smoke-config.yaml" ''{"model": "smoke"}'';
      authFile = pkgs.writeText "hermes-smoke-auth.json" ''{"synthetic": true}'';
      documents."AGENTS.md" = "workspace document";
      hermesHomeFiles."SOUL.md" = "home document";
    };
    sops.secrets.hermes-env.path = lib.mkForce "${smokeHome}/secret env";
  };
  smokeActivation = smokeConfiguration.config.home.activation;
  smokeOrder = map (entry: entry.name) (lib.hm.dag.topoSort smokeActivation).result;
  startsBefore =
    first: second:
    lib.lists.findFirstIndex (name: name == first) null smokeOrder
    < lib.lists.findFirstIndex (name: name == second) null smokeOrder;
  startupOrder =
    startsBefore "hermesAgentSetup" "hermesAgentEnvironment"
    && (
      if pkgs.stdenv.hostPlatform.isLinux then
        startsBefore "hermesAgentEnvironment" "reloadSystemd" && startsBefore "reloadSystemd" "sops-nix"
      else
        startsBefore "sops-nix" "hermesAgentEnvironment"
        && startsBefore "hermesAgentEnvironment" "setupLaunchAgents"
    );
  # Test tooling stays outside the runtime and uses PM's selected interpreter family.
  runtimeTestPython =
    (pkgs.callPackage "${inputs.hermes-agent}/nix/pythonLock.nix" { }).interpreter.withPackages
      (pythonPackages: [
        pythonPackages.pytest
        pythonPackages.pytest-asyncio
      ]);
  wrappedVoicePython =
    pkgs.runCommand "hermes-voice-discovery-python"
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
      }
      ''
        mkdir -p "$out/bin"
        ln -s ${configuration.config.services.hermes-agent.package.hermesVenv}/bin/python "$out/bin/python"
        ${configuration.config.services.hermes-agent.package.postFixup}
      '';
  gatewayHome = pkgs.runCommand "hermes-gateway-home" { } ''
    mkdir -p "$out/.nix-profile/bin"
    printf '#!${pkgs.runtimeShell}\nprintf "profile\\n"\n' > "$out/.nix-profile/bin/profile-tool"
    chmod +x "$out/.nix-profile/bin/profile-tool"
    printf '#!${pkgs.runtimeShell}\nexit 93\n' > "$out/.nix-profile/bin/node"
    chmod +x "$out/.nix-profile/bin/node"
  '';
  gatewayConfiguration =
    (mkConfiguration (
      pkgs.extend (
        _: previous: {
          getent = previous.writeShellScriptBin "getent" ''
            printf 'hermes-check:x:1000:1000:fixture:%s:%s\n' "$HOME" "$HERMES_TEST_SHELL"
          '';
        }
      )
    )).extendModules
      {
        modules = [
          ({ lib, ... }: {
            home.homeDirectory = lib.mkForce (builtins.unsafeDiscardStringContext "${gatewayHome}");
            sops.age.keyFile = lib.mkForce "${fixtureHome}/.config/sops/age/keys.txt";
          })
        ];
      };
  miseGatewayConfiguration = gatewayConfiguration.extendModules {
    modules = [
      {
        modules.shell.mise.enable = true;
        modules.development.hermesAgent.enableGateway = true;
        # A compatible package override must serve both gateway and snapshot activation.
        programs.mise.package = lib.mkOverride 75 (
          pkgs.writeShellScriptBin "mise" ''
            if [ "$1" = activate ]; then
              printf 'activate\n' >> "$HOME/mise-activations"
              if [ "''${HERMES_TEST_FAIL_MISE-}" = 1 ]; then
                exit 43
              fi
            fi
            exec ${lib.getExe pkgs.mise} "$@"
          ''
        );
      }
    ];
  };
  externalMiseGatewayConfiguration = miseGatewayConfiguration.extendModules {
    modules = [ { programs.mise.package = lib.mkForce null; } ];
  };
  miseConfigFile = pkgs.writeText "hermes-mise-config.yaml" ''
    # Preserve this user file byte-for-byte.
    terminal:
      auto_source_bashrc: false
      shell_init_files: ["~/explicit-first", "~/explicit-last"]
  '';
  miseConfigFileConfiguration = miseGatewayConfiguration.extendModules {
    modules = [
      {
        home.homeDirectory = lib.mkOverride 25 "/__hermes_mise_check__/home";
        services.hermes-agent = {
          hermesHome = "/__hermes_mise_check__/home/.hermes";
          configFile = miseConfigFile;
          settings.terminal.shell_init_files = [ "~/must-not-source" ];
        };
      }
    ];
  };
  miseConfigSetup = pkgs.writeText "hermes-mise-config-setup" miseConfigFileConfiguration.config.home.activation.hermesAgentSetup.data;
in
assert lib.all (condition: condition) [
  (check "external Hermes homes fail before activation" (
    lib.all (hermesHome: !accepts { services.hermes-agent.hermesHome = hermesHome; }) externalHomes
  ))
  (check "ambiguous path spellings fail before activation" (
    lib.all (hermesHome: !accepts { services.hermes-agent.hermesHome = hermesHome; }) nonCanonicalHomes
  ))
  (check "non-canonical HOME fails before activation" (
    !accepts { home.homeDirectory = lib.mkForce "${fixtureHome}/../hermes-check"; }
  ))
  (check "canonical homes and custom subdirectories evaluate" (
    lib.all (hermesHome: accepts { services.hermes-agent.hermesHome = hermesHome; }) [
      fixtureHome
      "${fixtureHome}/.hermes"
      "${fixtureHome}/custom hermes"
    ]
  ))
  (check "root HOME retains valid plugin destinations" (
    lib.all
      (
        hermesHome:
        accepts {
          home.homeDirectory = lib.mkForce "/";
          services.hermes-agent.hermesHome = hermesHome;
        }
      )
      [
        "/"
        "/state/hermes"
      ]
  ))
  (check "empty plugins preserve existing Hermes home support" (
    lib.all (
      hermesHome:
      accepts {
        services.hermes-agent.hermesHome = hermesHome;
        modules.development.hermesAgent.plugins = lib.mkForce { };
      }
    ) (externalHomes ++ nonCanonicalHomes)
  ))
  (check "disabled integration does not restrict Hermes home" (
    lib.all (
      hermesHome:
      accepts {
        services.hermes-agent.hermesHome = hermesHome;
        modules.development.hermesAgent.enable = lib.mkForce false;
      }
    ) (externalHomes ++ nonCanonicalHomes)
  ))
  (check "real sops activation orders the link before service startup" startupOrder)
];
pkgs.runCommand "check-hermes-agent"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.coreutils
    ];
    # The warmer race regressions bind a loopback HTTP server.
    __darwinAllowLocalNetworking = pkgs.stdenv.hostPlatform.isDarwin;
    passthru.tests = { inherit dashboard; };
    setup = smokeActivation.hermesAgentSetup.data;
    environment = smokeActivation.hermesAgentEnvironment.data;
    passAsFile = [
      "setup"
      "environment"
    ];
  }
  ''
    test -f ${dashboard}
    ${configuration.config.services.hermes-agent.package.hermesVenv}/bin/python -I -B \
      ${./hermes-provider.py} ${plugin}
    ${configuration.config.services.hermes-agent.package.hermesVenv}/bin/python -I -B - <<'PY'
    from importlib.resources import files

    assert files("persistence.core").joinpath("io_guard_allowlist.txt").is_file(), \
        "The installed wheel lost the storage I/O guard allowlist"
    PY
    ${configuration.config.services.hermes-agent.package.hermesVenv}/bin/python -I -B - <<'PY'
    from speech.transcription.languages import language_code

    for tag, expected in {
        "zh-Hans-HK": "zh-Hans",
        "zh-HK": "zh-Hant",
        "uz_Cyrl_UZ.UTF-8": "uz-Cyrl",
        "ja-Kana-JP": "ja-Kana",
        "uz-Latin-Russian": "uz-Latin-Russian",
    }.items():
        actual = language_code(tag)
        assert actual == expected, (tag, actual, expected)
    PY
    # Run selected upstream regressions, one fresh installed process per selector.
    # Copy fixtures and the contract renderer, never the source Python package.
    # Upstream child probes add their test root to PYTHONPATH.
    python3 - ${configuration.config.services.hermes-agent.package.hermesVenv}/bin/python \
      ${runtimeTestPython}/${runtimeTestPython.sitePackages} ${inputs.hermes-agent} <<'PY'
    import os
    from pathlib import Path
    import shutil
    import subprocess
    import sys
    import tempfile

    interpreter, pytest_path, source = sys.argv[1:]
    source = Path(source)
    warmer_test = "agent/prompt_cache_lifecycle/test_warmer_credential_refresh.py"
    artifact_contract = "contracts/core/test_literal_artifacts.py"
    retention_contract = "contracts/housekeeping/test_session_retention.py"
    routing_contract = "contracts/gateway/test_routing.py"
    cases = {
        "agent/test_prompt_cache_clock.py": [
            "test_nous_ceiling_is_data_on_the_wire_and_in_the_clock",
            "test_a_configured_ceiling_applies_on_the_measured_provider_path_too",
            "test_the_cache_moves_with_the_full_route_and_dies_at_compaction",
            "test_the_live_cold_indicator_ends_with_the_window_and_reads_cold_once_the_prefix_must_be_rewritten",
        ],
        warmer_test: [
            "test_a_401_gets_the_loops_one_refresh_and_exactly_one_resend",
            "test_refresh_does_not_send_after_losing_admission",
            "test_refresh_does_not_renew_after_losing_admission_under_credential_lock",
            "test_refresh_does_not_renew_after_tool_budget_becomes_idle",
            "test_refresh_attributes_401_to_the_client_that_sent",
            "test_keepalive_after_a_pool_row_renewal_sends_the_renewed_token_and_the_same_bytes",
            "test_401_does_not_renew_after_losing_admission_under_credential_lock",
            "test_401_does_not_resend_after_losing_admission_during_renewal",
            "test_401_retry_owns_its_client_when_the_shared_transport_closes",
            "test_warmer_preserves_active_anthropic_authorization_after_config_change",
            "test_bedrock_warmer_owns_transport_and_preserves_active_bearer",
            "test_a_late_401_never_renews_or_resends_past_the_turn",
            "test_a_pool_row_revoked_before_expiry_is_renewed_and_never_rotated",
            "test_a_relayed_connect_failure_401_is_not_a_rejected_key",
            "test_401_retry_uses_the_current_budget_after_tool_completion",
            "test_env_rotation_does_not_publish_a_mismatched_client_and_key",
            "test_anthropic_pool_swap_does_not_expose_a_partially_published_client",
            "test_refresh_does_not_expose_the_client_before_admission",
            "test_nous_oauth_turn_does_not_wait_for_dotenv_adoption",
            "test_401_retry_uses_its_own_in_flight_timestamp",
            "test_nous_401_does_not_renew_a_replacement_bearer",
            "test_nous_stale_401_is_handled_before_the_turn_pool",
            "test_nous_execution_middleware_authorization_reaches_pool_recovery",
        ],
        "agent/prompt_cache_lifecycle/test_backtest_rulings.py": [
            "test_2_a_human_auto_chat_sends_5m_until_its_first_long_pause_then_1h_for_good",
        ],
        "agent/prompt_cache_lifecycle/test_budget_and_caps.py": [
            "test_a_keep_alive_on_the_wire_when_its_run_is_replaced_still_counts_against_the_user_turn",
            "test_a_miss_that_lands_after_its_run_was_replaced_still_ends_the_budget_and_decides_step_two",
        ],
        "agent/prompt_cache_lifecycle/test_review_round_two.py": [
            "test_a_late_miss_after_its_run_ended_with_no_successor_still_decides_step_two",
        ],
        "agent/prompt_cache_lifecycle/test_warmer.py": [
            "test_replay_is_the_original_request_capped_at_one_token",
        ],
        "agent/prompt_cache_lifecycle/test_miss.py": [
            "test_a_session_switch_on_a_reused_agent_starts_the_new_chats_ledger_and_resume_restores_the_old",
            "test_the_miss_ledger_observes_the_request_execution_middleware_sent",
        ],
        "agent/test_run_agent.py": [
            "TestSessionFilenameSafety::test_safe_session_filename_component_contains_traversal",
        ],
        "agent/test_request_dump_structured_redaction.py": [
            "test_request_dump_keeps_no_attached_media",
        ],
        "agent/prompt_cache_lifecycle/test_warmer_races.py": [
            "test_a_refresh_from_before_a_reset_stays_out_of_the_new_sessions_totals",
            "test_a_reset_never_lands_between_the_epoch_check_and_the_add",
        ],
        "agent/test_moa_usage_and_context.py": [
            "test_session_totals_lock_identity_persists_across_warmer_creation",
            "test_session_totals_lock_serializes_late_booking_against_reset_without_warmer",
        ],
        "agent/test_error_classifier_auth_status_throttle.py": [
            "test_limit_named_by_code_or_type_is_retried_without_judging_the_key",
            "test_overload_named_as_a_throttle_on_a_401_does_not_refresh_the_login",
            "test_throttled_key_gets_the_short_429_bench",
        ],
        "agent/test_credential_pool_nous_transient_401.py": [
            "test_a_401_retries_at_once_with_a_key_a_peer_rotated_into_the_store",
            "test_a_store_that_keeps_changing_gets_bounded_fast_retries_and_a_stop_ends_them",
            "test_a_401_retry_never_moves_the_key_to_a_non_nous_stored_route",
        ],
        "agent/test_audio_route_safety.py": [
            "test_audio_too_large_400_retires_and_retries_once",
            "test_invalid_saved_video_frame_count_does_not_consume_markers",
            "test_413_retires_a_replayed_video_with_a_shortened_label",
        ],
        "providers/test_google_cutover_surface.py": [
            "test_core_helpers_vertex_and_env_blocklist_work_without_google_plugin",
        ],
        "tools/test_local_env_cwd_recovery_executes.py": [
            "test_dead_cwd_runs_in_fallback_and_reports_it_once",
            "test_terminal_tool_recovers_a_dead_session_cwd_with_a_model_notice",
        ],
        "tui_gateway/test_served_profile_child_env.py": [
            "test_model_driving_children_carry_the_served_profiles_provider_key",
            "test_a_dashboard_chat_for_another_profile_starts_with_none_of_the_launch_profiles_residue",
            "test_a_scope_stamped_for_another_profile_names_the_home_and_its_scrub_policy",
        ],
        "agent/test_redact_secret_sources_lifecycle.py": [
            "test_removed_routed_source_releases_mask",
            "test_startup_publish_leaves_the_redact_secrets_bridge_in_charge",
        ],
        "secret_sources/test_applied_secret_redaction.py": [
            "test_a_revoked_key_is_unmasked_and_its_replacement_masked_on_reload",
        ],
        "tools/test_tts_command_providers.py": [
            "TestGenerateCommandTts::test_writes_output_file",
            "TestGenerateCommandTts::test_model_chosen_output_path_never_reaches_the_shell",
        ],
        "speech/test_tinyasr.py": [
            "test_an_update_moves_only_the_old_default",
            "test_language_tags_map_to_a_model",
            "test_using_only_what_is_installed_never_installs_ffmpeg",
        ],
        "hermes_cli/test_sessions_removed_cost_filters.py": [
            "test_script_args_with_a_removed_cost_bound_are_refused",
            "test_http_prune_refuses_a_removed_cost_field",
            "test_gateway_prune_refuses_a_removed_cost_filter",
        ],
        "hermes_cli/test_program_resume.py": [
            "test_the_env_load_claims_the_token_before_any_child_can_start",
        ],
        "hermes_cli/test_env_loader.py": [
            "test_launch_home_secrets_config_ignores_a_routed_home_override",
        ],
        "hermes_cli/test_secret_source_refresh_launch_scope.py": [
            "test_forced_rediscovery_keeps_launch_env_in_the_bound_launch_scope",
            "test_a_rotated_then_removed_sources_write_leaves_the_frozen_launch_env",
            "test_the_launch_launchers_env_file_template_follows_the_frozen_env_through_a_rotation_and_removal",
            "test_the_launch_launchers_env_file_template_keeps_a_sources_value_equal_to_what_the_env_file_published",
            "test_an_unstamped_scope_on_a_pinned_host_belongs_to_the_pinned_home",
        ],
        "tools/test_hermes_subprocess_env.py": [
            "TestInternalDynamicSecrets::test_osc7577_token_scrubbed_from_subprocesses",
        ],
        artifact_contract: [
            "test_delete_removes_only_the_addressed_session_artifacts",
        ],
        routing_contract: [
            "test_prune_never_active_removes_the_artifacts_of_every_id_it_deleted",
        ],
        retention_contract: [
            "test_delete_runs_hook_then_media_collection_then_transcript_removal",
            "test_nothing_removed_still_collects_media",
            "test_unlink_unheld_keeps_file_when_alias_lookup_fails",
            "test_unlink_unheld_removes_file_when_alias_parent_is_not_a_directory",
            "test_unlink_unheld_removes_encodes_before_the_last_source",
        ],
        "agent/test_request_media_reuse.py": [
            "test_a_native_video_is_encoded_once",
        ],
        "agent/test_clip_replay.py": [
            "test_a_reencoded_clip_is_the_same_bytes_for_every_agent_and_leaves_with_its_last_copy",
            "test_inherited_shared_encode_is_reused_and_both_formats_leave_with_last_source",
            "test_readable_inherited_encode_is_reused_when_rename_fails",
            "test_inherited_encode_within_cap_leaves_larger_canonical_intact",
            "test_repeated_tight_caps_reuse_the_smaller_canonical_encode",
            "test_cached_encode_read_is_bounded_and_rejects_size_changes",
            "test_concurrent_migration_reuses_the_canonical_encode",
            "test_concurrent_fitting_publish_wins_over_the_local_encode",
            "test_a_clip_is_sent_and_dropped_without_touching_an_attachment_of_any_name",
            "test_an_encode_v1_1_1_left_beside_a_clip_goes_with_it_and_blocks_no_attachment",
        ],
        "neutral/test_neutral_helpers.py": [
            "test_a_rescued_transcript_appends_under_the_callers_directory",
            "test_a_rescued_transcript_of_a_path_shaped_id_stays_in_the_directory",
            "test_rescue_keeps_private_transcript_when_identity_write_fails",
            "test_an_existing_rescue_without_identity_is_not_attributed_retroactively",
        ],
        "agent/test_flush_diverts_on_corrupt_state_db.py": [
            "test_flush_diverts_batch_to_jsonl_when_handle_is_quarantined",
        ],
        "gateway/test_session_db_replaced_fallback.py": [
            "test_replaced_state_db_diverts_pending_without_fts_rebuild",
        ],
        "gateway/test_session_db_corrupt_fallback.py": [
            "test_corrupt_state_db_diverts_pending_without_fts_rebuild",
        ],
        "hermes_cli/test_profile_export_credentials.py": [
            "TestExportSecretScrub::test_export_redacts_a_large_rescued_transcript_without_touching_the_source",
        ],
        "hermes_cli/test_library_items_cache.py": [
            "test_a_library_put_across_prune_cannot_leave_a_retired_entry",
            "test_a_library_put_across_delete_is_cleaned_up_without_blocking",
        ],
        "hermes_cli/test_sessions_delete.py": [
            "test_sessions_delete_accepts_unique_id_prefix",
            "test_delete_cli_reports_ambiguous_cleanup_and_replay_does_not_select",
        ],
        "hermes_cli/test_sessions_prune_via_owner.py": [
            "test_prune_cli_distinguishes_manual_review_and_selection_from_cleanup_only",
            "test_never_active_prune_cli_can_retry_failed_rescue_unlink_without_selecting",
            "test_never_active_prune_cli_reports_commits_when_checkpoint_is_interrupted",
            "test_prune_cli_rejects_cleanup_only_with_selection",
        ],
        "hermes_cli/test_web_server.py": [
            "test_direct_delete_http_reports_retry_and_manual_without_reselecting",
            "test_prune_http_keeps_manual_status_and_cleanup_never_reselects",
            "test_prune_http_cleanup_drains_only_named_profile_media_receipts",
        ],
        "test_session_retention.py": [
            "test_removal_finds_the_request_dump_of_an_id_with_other_characters",
            "test_removing_a_session_keeps_the_files_of_one_with_a_similar_id",
            "test_deleting_an_exact_id_keeps_the_other_id_and_ambiguous_legacy_rescue",
            "test_prune_preserves_ambiguous_rescue_from_older_writer",
            "test_prune_retries_exact_rescue_after_unlink_failure",
            "test_removing_many_sessions_lists_the_transcript_directory_once",
            "test_retry_acknowledges_impossible_legacy_snapshot",
            "test_retry_keeps_receipt_when_name_error_does_not_prove_an_impossible_leaf",
            "test_retry_removes_hashed_dump_when_fixed_filename_is_impossible",
            "test_reap_replays_only_profile_local_transcript_cleanup",
            "test_unverified_legacy_dump_keeps_receipt_without_blocking_auto_prune_cadence",
            "test_prune_replay_forgets_only_retired_library_entries_in_its_profile",
            "test_prune_hook_can_read_transcript_before_concurrent_replay",
            "test_partial_prune_keeps_original_interrupt_when_notification_fails",
            "test_second_interrupt_during_prune_cleanup_retains_committed_ids",
            "test_prune_distinguishes_selection_contention_from_cleanup",
            "test_expired_prune_fence_survives_until_its_receipt_is_acknowledged",
            "test_prune_retries_linked_spillover_from_its_original",
            "test_cleanup_retires_both_media_layouts_without_releasing_held_aliases",
            "test_cleanup_does_not_follow_redirected_media_root_or_digest",
            "test_direct_delete_receipt_never_authorizes_redirected_transcripts",
            "test_retired_video_candidate_survives_failed_encode_unlink",
            "test_retired_video_candidate_with_nondirectory_parent_needs_no_retry",
            "test_release_unheld_media_reports_failure_when_identities_are_unavailable",
        ],
        "gateway/test_prompt_attachments.py": [
            "test_refused_image_capture_is_released_without_masking_the_refusal",
        ],
        "gateway/test_session_prune_cleanup.py": [
            "test_cleanup_error_after_a_clean_prune_still_retires_the_deleted_ids",
            "test_cleanup_error_after_a_partial_prune_still_retires_the_committed_ids",
            "test_a_prune_that_deleted_nothing_still_collects_retired_media",
            "test_never_active_prune_retries_parent_and_delegate_rescues_without_selecting",
            "test_never_active_cleanup_does_not_follow_a_redirected_sessions_directory",
            "test_video_scratch_survives_live_prune_then_cleans_up",
            "test_native_video_sweep_keeps_live_publish_and_removes_abandoned_stages",
            "test_video_sweep_lists_cache_directories_without_the_lease_lock",
            "test_video_sweep_rechecks_inherited_directory_before_unlink",
            "test_video_sweep_does_not_follow_cache_or_stage_directory_aliases",
            "test_encode_publish_and_sweep_require_known_source_state",
            "test_encode_publish_verifies_legacy_source_outside_the_lock",
            "test_prune_keeps_shared_encode_and_legacy_attachment",
            "test_last_source_retirement_ignores_optional_encode_removed_during_hash",
        ],
        "gateway/test_unadmitted_media_retention.py": [
            "test_the_sweep_collects_an_encode_whose_clip_is_gone",
            "test_collecting_an_encode_never_takes_the_one_a_new_capture_uses[release]",
            "test_collecting_an_encode_never_takes_the_one_a_new_capture_uses[sweep]",
            "test_capture_hashes_legacy_only_outside_the_lease_lock",
            "test_capture_preserves_legacy_attachment_replacing_an_old_encode",
            "test_retiring_twins_hashes_a_legacy_attachment_once_outside_the_lock",
        ],
        "persistence_sqlite/housekeeping/test_prune_conversation_fixed_point.py": [
            "test_ghost_sweep_keeps_the_reset_ancestor_of_a_kept_compression_segment",
            "test_ghost_sweep_keeps_a_compression_parent_whose_continuation_the_conversation_rule_kept",
        ],
        "persistence_sqlite/conversation/test_accounting_batch.py": [
            "test_deltas_are_not_applied_again_after_a_failed_commit",
            "test_a_commit_that_rolled_back_loses_no_delta",
        ],
        "persistence_sqlite/core/test_holder_lock_bounds.py": [
            "test_checkpoint_is_skipped_instead_of_waiting_on_a_held_writer_mutex",
            "test_read_degraded_to_the_writer_connection_refuses_contention",
        ],
    }
    if sys.platform == "linux":
        cases["pm/test_linux_build_compilers.py"] = [
            "test_staged_copy_of_pinned_interpreter_gets_gcc_defaults",
        ]
    runner = """
    import sys
    import hermes_cli.env_loader, agent.redact_secret_sources, speech.command_provider
    import utils, agent.prompt_caching, agent.prompt_cache_clock
    import terminal_backends.local, terminal_backends.process_registry_wait
    sys.path.append(sys.argv.pop(1))
    sys.path.insert(0, sys.argv.pop(1))
    import pytest

    class InstalledTestFixtures:
        @pytest.fixture(autouse=True)
        def scratch_prune_spawns(self, monkeypatch):
            # Keep detached cleanup out of installed tests, as upstream conftest does.
            import hermes_constants_scratch_detach
            spawned = []
            monkeypatch.setattr(hermes_constants_scratch_detach, "spawn_prune",
                                lambda scratch, **_who_collects: spawned.append(scratch))
            return spawned

    raise SystemExit(pytest.main(sys.argv[1:], plugins=[InstalledTestFixtures()]))
    """
    with tempfile.TemporaryDirectory(prefix="hermes-installed-delta-") as temporary:
        root = Path(temporary)
        helpers = (
            "__init__.py",
            "agent/__init__.py",
            "agent/prompt_cache_lifecycle/__init__.py",
            "agent/test_image_replay.py",
            "agent/test_session_reset_fix.py",
            "contracts/__init__.py",
            "contracts/_concurrency.py",
            "contracts/_scopes.py",
            "contracts/_sqlite_backend.py",
            "contracts/_sqlite_seams.py",
            "contracts/_waiting.py",
            "contracts/conftest.py",
            "contracts/test_seam_verbs.py",
            "fixtures/__init__.py",
            "fixtures/storage_holder.py",
            "fixtures/storage_read.py",
            "fixtures/storage_seed.py",
            "gateway/fixtures/storage_handles.py",
            "gateway/test_housekeeping_profile_scope.py",
            "gateway/test_multiplex_session_db_profile_scope.py",
            "hermes_cli/test_auth_nous_provider.py",
            "hermes_cli/test_empty_session_hygiene.py",
            "hermes_cli/serve_handler_ledger.json",
            "persistence_sqlite/conversation_store/test_session_delete.py",
            "persistence_sqlite/housekeeping/test_auto_prune_and_vacuum.py",
            "persistence_sqlite/housekeeping/test_delete_compression_chain.py",
            "test_hermes_state_standin.py",
            "tui_gateway/test_onboarding_fresh_launch.py",
            "tui_gateway/test_onboarding_session.py",
            "waiting.py",
        )

        def copy_source(relative):
            target = root / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / relative, target)
            return target

        def apply_pinned_patch(patch):
            applied = subprocess.run(
                ["${pkgs.patch}/bin/patch", "--batch", "--forward", "--fuzz=0", "-p1", "-i", patch],
                cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
            )
            if applied.returncode or "offset" in applied.stdout:
                raise RuntimeError(f"{patch} does not match the pinned source:\n{applied.stdout}")

        environment = {
            "HOME": str(root), "HERMES_HOME": str(root / "hermes"), "TMPDIR": str(root),
            "PATH": "${
              lib.makeBinPath [
                pkgs.coreutils
                pkgs.bash
              ]
            }",
            "HERMES_DISABLE_LAZY_INSTALLS": "1", "HERMES_TEST_ISOLATION": "1",
            "PYTEST_DISABLE_PLUGIN_AUTOLOAD": "1",
        }
        # The frontend patch must match the schemas rendered by the installed wheel.
        generator = copy_source("scripts/gen_gateway_contracts.py")
        for artifact in ("gateway-contract.generated.ts", "gateway-contract.openrpc.json"):
            copy_source(f"apps/shared/src/{artifact}")
        apply_pinned_patch("${../patches/hermes-agent-prune-rpc-contract.patch}")
        subprocess.run(
            [interpreter, "-I", "-B", str(generator), "--check"],
            cwd=root, env=environment, check=True, timeout=120,
        )

        # The wheel source excludes tests. Patch only this isolated test copy.
        for relative in (*cases, *helpers):
            copy_source(Path("tests") / relative)
        for fixture in (source / "tests/contracts/_reference").rglob("*.py"):
            copy_source(fixture.relative_to(source))
        for test_patch in (
            "${../patches/hermes-agent-cache-warm-admission-tests.patch}",
            "${../patches/hermes-agent-prune-consistency-tests.patch}",
        ):
            apply_pinned_patch(test_patch)
        for relative, selectors in cases.items():
            test = root / "tests" / relative
            # Load only the contract backend fixtures, not the global upstream conftest.
            plugins = ["-p", "tests.contracts.conftest"] if relative in (artifact_contract, retention_contract, routing_contract) else []
            # Upstream conftest resets process-global state; isolate each selector instead.
            for selector in selectors:
                subprocess.run(
                    [interpreter, "-I", "-B", "-c", runner, pytest_path, str(root),
                     "-c", os.devnull, "--noconftest", "--import-mode=importlib", "-p", "no:cacheprovider",
                     "-p", "pytest_asyncio.plugin", *plugins,
                     "-o", "markers=platforms(*ids): supported platforms\nrequire_symlinks: requires POSIX symlinks",
                     "-q", str(test) + "::" + selector],
                    cwd=root, env=environment, check=True, timeout=120,
                )
    PY
    ${lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
      # Same wrapper fixup and exact locked wheel; no compiler on caller PATH.
      PATH=${pkgs.coreutils}/bin ${wrappedVoicePython}/bin/python - <<'PY'
      import ctypes.util
      import sounddevice
      assert ctypes.util.find_library("portaudio")
      assert sounddevice._lib is not None
      PY
    ''}
    python3 - ${gatewayConfiguration.config.services.hermes-agent.package.integrationGatewayLogin} ${gatewayHome} <<'PY'
    import json
    import os
    from pathlib import Path
    import subprocess
    import sys
    import tempfile

    gateway, profile = sys.argv[1:]
    arguments = ["two words", "single'quote", "", "$HOME; false", "%literal"]
    probe = """
    import json, os, shutil, sys
    print(json.dumps({
        "pid": os.getpid(), "argv": sys.argv[1:], "shell": os.environ["SHELL"],
        "login": os.environ["HERMES_LOGIN_READY"],
        "tools": {name: shutil.which(name) for name in
                  ("priority-tool", "profile-tool", "inherited-tool", "sh")},
    }))
    """
    with tempfile.TemporaryDirectory() as temporary:
        home = Path(temporary)
        login_bin, inherited_bin = home / "login bin", home / "inherited bin"
        for directory, names in (
            (login_bin, ["priority-tool"]),
            (inherited_bin, ["priority-tool", "inherited-tool"]),
        ):
            directory.mkdir()
            for name in names:
                executable = directory / name
                executable.write_text("#!${pkgs.runtimeShell}\nexit 0\n")
                executable.chmod(0o755)
        login = (
            'case "$-" in *i*) exit 91;; esac\n'
            'command -v sh >/dev/null || exit 92\n'
            'export HERMES_LOGIN_READY=1\nexport PATH="$HOME/login bin"\n'
        )
        for filename in (".zprofile", ".bash_profile"):
            (home / filename).write_text(login)
        for shell in ("${pkgs.zsh}/bin/zsh", "${pkgs.bash}/bin/bash"):
            environment = {
                "HOME": str(home), "PATH": str(inherited_bin), "LC_ALL": "C",
                "HERMES_TEST_SHELL": shell, "SHELL": "/not-the-account-shell",
            }
            process = subprocess.Popen(
                [gateway, sys.executable, "-c", probe, *arguments],
                env=environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            stdout, stderr = process.communicate(timeout=15)
            assert process.returncode == 0, (stdout, stderr)
            result = json.loads(stdout)
            assert result["pid"] == process.pid, "launcher must exec the gateway"
            assert result["argv"] == arguments and result["shell"] == shell
            assert result["login"] == "1"
            assert result["tools"]["priority-tool"] == str(login_bin / "priority-tool")
            assert result["tools"]["profile-tool"] == profile + "/.nix-profile/bin/profile-tool"
            assert result["tools"]["inherited-tool"] == str(inherited_bin / "inherited-tool")
            assert result["tools"]["sh"], "POSIX tools lost after login reset PATH"
            status = subprocess.run(
                [gateway, sys.executable, "-c", "raise SystemExit(37)"],
                env=environment, timeout=15,
            )
            assert status.returncode == 37
        environment["HERMES_TEST_SHELL"] = "${pkgs.coreutils}/bin/false"
        rejected = subprocess.run(
            [gateway, sys.executable, "-c", "raise SystemExit(0)"],
            env=environment, capture_output=True, text=True, timeout=15,
        )
        assert rejected.returncode == 1 and "POSIX-compatible login shell" in rejected.stderr
    print("gateway login: bash/zsh, PATH precedence, argv, exec and exit status passed")
    PY
    python3 ${./hermes-mise.py} \
      --gateway ${miseGatewayConfiguration.config.services.hermes-agent.package.integrationGatewayLogin} \
      --disabled-gateway ${gatewayConfiguration.config.services.hermes-agent.package.integrationGatewayLogin} \
      --null-gateway ${externalMiseGatewayConfiguration.config.services.hermes-agent.package.integrationGatewayLogin} \
      --python ${miseGatewayConfiguration.config.services.hermes-agent.package.hermesVenv}/bin/python3 \
      --mise ${lib.getExe miseGatewayConfiguration.config.programs.mise.package} \
      --node ${pkgs.nodejs_22.version} ${pkgs.nodejs_22} \
      --node ${pkgs.nodejs_24.version} ${pkgs.nodejs_24} \
      --shell ${pkgs.bash}/bin/bash \
      --shell ${pkgs.zsh}/bin/zsh \
      --runtime-path ${
        lib.makeBinPath [
          pkgs.coreutils
          pkgs.bash
          pkgs.gawk
          pkgs.gnugrep
        ]
      } \
      --runtime-shell ${pkgs.runtimeShell} \
      --profile ${gatewayHome} \
      --config-setup ${miseConfigSetup} \
      --config-file ${miseConfigFile} \
      --activation-library ${home-manager}/lib/bash/home-manager.sh
    python3 - ${smokeConfiguration.config.services.hermes-agent.package.integrationSecretGate} ${gatewayConfiguration.config.services.hermes-agent.package.integrationGatewayLogin} <<'PY'
    import json
    import os
    from pathlib import Path
    import subprocess
    import sys
    import tempfile
    import time
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary)
        secret = root / "home with spaces/secret env"
        secret.parent.mkdir(parents=True)
        gate = root / "gate"
        gate.write_text(Path(sys.argv[1]).read_text().replace("${smokeRoot}", temporary))
        gate.chmod(0o755)
        login_marker = root / "login-ready"
        (root / ".zprofile").write_text('printf ready > "$HOME/login-ready"\n')
        environment = dict(
            os.environ, HOME=str(root),
            HERMES_TEST_SHELL="${pkgs.zsh}/bin/zsh", SHELL="/not-the-account-shell",
        )
        argv = ["two words", "' literal $HOME `false`", ""]
        child = subprocess.Popen(
            [str(gate), sys.argv[2], sys.executable, "-c",
             "import json,os,sys; print(json.dumps({'argv':sys.argv[1:],'pid':os.getpid()}))", *argv],
            env=environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        time.sleep(0.2)
        assert child.poll() is None and not login_marker.exists(), "login started before secret"
        secret.write_text("SYNTHETIC=ready\n")
        stdout, stderr = child.communicate(timeout=5)
        assert child.returncode == 0, stderr
        assert json.loads(stdout) == {"argv": argv, "pid": child.pid}, stdout
        assert login_marker.read_text() == "ready"
    PY
    python3 - "$setupPath" "$environmentPath" <<'PY'
    import os
    from pathlib import Path
    import shlex
    import stat
    import subprocess
    import sys
    import tempfile

    with tempfile.TemporaryDirectory(prefix="hermes-activation-", dir=os.environ["TMPDIR"]) as temporary:
        root = Path(temporary)
        home = root / "home with spaces"
        state = home / "custom hermes"
        workspace = home / "working directory"
        secret = home / "secret env"
        setup, environment = [
            Path(path).read_text().replace("${smokeRoot}", temporary)
            for path in sys.argv[1:]
        ]
        prelude = "source " + shlex.quote("${home-manager}/lib/bash/home-manager.sh") + "\n"

        def activate(script, dry=False):
            env = os.environ.copy()
            env.pop("DRY_RUN", None)
            env["DRY_RUN_CMD"] = ""
            if dry:
                env["DRY_RUN"] = "1"
                env["DRY_RUN_CMD"] = "echo"
            subprocess.run(
                ["bash", "-euc", prelude + script],
                env=env, check=True, capture_output=True, text=True,
            )

        activate(setup + environment, dry=True)
        assert not home.exists(), "first dry run created Hermes state"

        activate(setup)
        activate(environment)
        link = state / ".env"
        assert link.is_symlink() and os.readlink(link) == str(secret)
        assert not link.exists(), "first activation must allow a not-yet-materialized sops target"
        assert (state / "config.yaml").read_text() == '{"model": "smoke"}'
        assert stat.S_IMODE((state / "config.yaml").stat().st_mode) == 0o600
        assert (state / ".managed").read_text() == "home-manager"
        assert (state / "SOUL.md").read_text() == "home document\n"
        assert (workspace / "AGENTS.md").read_text() == "workspace document\n"

        secret.write_text("SYNTHETIC_CREDENTIAL=first\n")
        secret.chmod(0o600)
        assert link.read_text() == secret.read_text()
        (state / "auth.json").write_text('{"runtime": true}')
        activate(setup + environment)
        assert (state / "auth.json").read_text() == '{"runtime": true}'
        secret.write_text("SYNTHETIC_CREDENTIAL=rotated\n")
        assert link.read_text() == secret.read_text(), "stable link did not follow secret refresh"
        before = {p: p.lstat().st_mtime_ns for p in home.rglob("*")}
        activate(setup + environment, dry=True)
        assert before == {p: p.lstat().st_mtime_ns for p in home.rglob("*")}
    PY
    touch "$out"
  ''
