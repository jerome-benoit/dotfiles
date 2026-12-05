# Patch and Workaround Tracking

This register tracks carried patches, `Workaround:` use sites and confirmed
compatibility follow-ups. The lock and package pin files select the sources.
Recorded upstream statuses do not prove that the selected source includes a fix.

- **Tracked:** exact report, proposal, or documented managed capability.
- **Partial:** the cited threads do not cover the whole local behavior.
- **Local:** downstream policy or platform packaging compatibility. A
  related upstream thread is context, not a request to change upstream policy.
- **Needs evidence:** confirm the reproducer or ownership before reporting.

At each input refresh, reconcile this inventory against the patch directory
and source comments. Read linked threads, identify fix commits or released
artifacts, and verify the selected source with the workaround removed before
retiring it. Record keep, rebase or remove for each entry in the refresh PR.
See the [refresh procedure](../.serena/memories/processes/patch_refresh.md).

## Carried patches

| Patch | Tracking | Review before removal |
| --- | --- | --- |
| [`agent-of-empires-cursor-executable.patch`](agent-of-empires-cursor-executable.patch) | **Tracked** — [agent-of-empires PR #6049](https://github.com/agent-of-empires/agent-of-empires/pull/6049) (open), [agent-of-empires #5993](https://github.com/agent-of-empires/agent-of-empires/issues/5993) (open) | Remove when the selected Cursor package exports `agent` or the pinned AoE detects and launches `cursor-agent`. Drop `NIX_AOE_WHICH` when the local Unix regression no longer needs it. |
| [`caveman-blocks-config-root.patch`](caveman-blocks-config-root.patch) | **Partial** — [blocks #21](https://github.com/caveman-ai/blocks/issues/21) (open) | remove when detection and install/status/uninstall share OPENCODE_CONFIG_DIR, XDG_CONFIG_HOME/opencode, then ~/.config/opencode precedence; relative effective roots fail without writes; foreign files, alternate roots, and stable launcher targets are preserved. |
| [`caveman-blocks-nix-hooks.patch`](caveman-blocks-nix-hooks.patch) | **Tracked** — [blocks #25](https://github.com/caveman-ai/blocks/issues/25) (open) | Remove when install and refresh atomically link the selected profile wrapper. Refresh must replace same-version copies and stale links without installing absent hooks. |
| [`caveman-blocks-opencode2.patch`](caveman-blocks-opencode2.patch) | **Tracked** — [blocks PR #17](https://github.com/caveman-ai/blocks/pull/17) (open), [blocks #16](https://github.com/caveman-ai/blocks/issues/16) (open), [blocks #18](https://github.com/caveman-ai/blocks/issues/18) (open), [blocks #19](https://github.com/caveman-ai/blocks/issues/19) (open) | remove only with both APIs, invocation identity, stale-hint cleanup and project-relative/tilde workdirs. |
| [`caveman-cli-config-root.patch`](caveman-cli-config-root.patch) | **Local** — [caveman #1485](https://github.com/JuliusBrussee/caveman/issues/1485) (closed), [caveman PR #1507](https://github.com/JuliusBrussee/caveman/pull/1507) (open), [caveman PR #1518](https://github.com/JuliusBrussee/caveman/pull/1518) (merged `8d31f1b9`) | #1518 is in the pin and preserves trailing spaces. Retire when the CLI rejects nonempty relative overrides, preserves absolute overrides and shared precedence, and on disable restores the config and clears the saved Auto model only at the journaled path, even after a directory change. |
| [`caveman-hermes-codemode-scope.patch`](caveman-hermes-codemode-scope.patch) | **Partial** — [caveman PR #1565](https://github.com/JuliusBrussee/caveman/pull/1565) (merged `af5c6b08`), [caveman #1563](https://github.com/JuliusBrussee/caveman/issues/1563) (closed) | #1565 is in the source-built CLI pin. Verify filter preservation and safe config writeback there; assess the separately pinned companion under its own entry. Use private upstream review for security-sensitive gaps. |
| [`caveman-hermes-native-yaml.patch`](caveman-hermes-native-yaml.patch) | **Partial** — [caveman PR #1565](https://github.com/JuliusBrussee/caveman/pull/1565) (merged `af5c6b08`), [caveman PR #1395](https://github.com/JuliusBrussee/caveman/pull/1395) (merged `82cc691f`), [caveman PR #1501](https://github.com/JuliusBrussee/caveman/pull/1501) (closed unmerged) | Check shared Native/Shrink ownership and lossless restore end to end; the merged YAML fixes do not cover the whole local contract. |
| [`caveman-installer-config-root.patch`](caveman-installer-config-root.patch) | **Local** — [caveman #1485](https://github.com/JuliusBrussee/caveman/issues/1485) (closed), [caveman PR #1507](https://github.com/JuliusBrussee/caveman/pull/1507) (open), [caveman PR #1518](https://github.com/JuliusBrussee/caveman/pull/1518) (merged `8d31f1b9`) | #1518 preserves trailing spaces. Retire only when the installer and copied plugin reject nonempty relative overrides and preserve absolute overrides verbatim. |
| [`caveman-installer-settings-permissions.patch`](caveman-installer-settings-permissions.patch) | **Local** — — | Keep the local mode-preservation policy; upstream intentionally normalizes settings to 0600. |
| [`caveman-nix-installer-paths.patch`](caveman-nix-installer-paths.patch) | **Partial** — [caveman #863](https://github.com/JuliusBrussee/caveman/issues/863) (open) | remove when installers/prepared plugins preserve private runtimes, scoped payload ownership, transactional journals and detach-before-removal. |
| [`caveman-nix-managed-install.patch`](caveman-nix-managed-install.patch) | **Partial** — [caveman #863](https://github.com/JuliusBrussee/caveman/issues/863) (open) | remove when setupInstall, durable CLI installation and module downloads all refuse managed replacement before effects. |
| [`caveman-nix-registration-paths.patch`](caveman-nix-registration-paths.patch) | **Partial** — [caveman #863](https://github.com/JuliusBrussee/caveman/issues/863) (open), [dotfiles #264](https://github.com/jerome-benoit/dotfiles/issues/264) (closed) | remove when all durable registrations and active journal commands use lexical profile paths while ephemeral execution remains closure-local. |
| [`caveman-opencode-shrink-workdir.patch`](caveman-opencode-shrink-workdir.patch) | **Tracked** — [caveman #1578](https://github.com/JuliusBrussee/caveman/issues/1578) (open), [caveman PR #1595](https://github.com/JuliusBrussee/caveman/pull/1595) (open) | remove when both Shrink adapters pass their served project directory to the subprocess. |
| [`caveman-proxy-websocket.patch`](caveman-proxy-websocket.patch) | **Partial** — [caveman #1621](https://github.com/JuliusBrussee/caveman/issues/1621) (open), [caveman PR #1638](https://github.com/JuliusBrussee/caveman/pull/1638) (open), [caveman #1622](https://github.com/JuliusBrussee/caveman/issues/1622) (open), [caveman PR #1637](https://github.com/JuliusBrussee/caveman/pull/1637) (open) | Verify oversized framing and the subscription gate separately. Keep the direct recovery, explicit pass-through and continuation guards until the pin covers each. Route sensitive findings through the private upstream process. |
| [`caveman-trim2-http-status.patch`](caveman-trim2-http-status.patch) | **Tracked** — [caveman #1629](https://github.com/JuliusBrussee/caveman/issues/1629) (open), [caveman PR #1632](https://github.com/JuliusBrussee/caveman/pull/1632) (open) | remove when upstream recognizes JSON HTTP 5xx statuses in pinning and summaries. |
| [`colibri-gpu-launch-defaults.patch`](colibri-gpu-launch-defaults.patch) | **Tracked** — [colibri #3235](https://github.com/JustVugg/colibri/issues/3235) (open), [colibri PR #3238](https://github.com/JustVugg/colibri/pull/3238) (open), [colibri comment on PR #3238](https://github.com/JustVugg/colibri/pull/3238#issuecomment-7414268359) (open), [colibri #3244](https://github.com/JustVugg/colibri/issues/3244) (open), [colibri PR #3245](https://github.com/JustVugg/colibri/pull/3245) (open), [colibri #3246](https://github.com/JustVugg/colibri/issues/3246) (open) | Check backend ordering, profile precedence, tier opt-outs, V4 cache sizing and strict validation. The local launcher keeps the normal OpenMP team and probe and does not set `COLI_VK_HYBRID_SCHED=dynamic` by default. #3245 checks a host-pool opt-out but does not establish that the pool started. |
| [`colibri-openmp-cgroup-quota.patch`](colibri-openmp-cgroup-quota.patch) | **Tracked** — [colibri #3038](https://github.com/JustVugg/colibri/issues/3038) (closed), [colibri PR #3106](https://github.com/JustVugg/colibri/pull/3106) (merged `36ad7197`), [colibri #3243](https://github.com/JustVugg/colibri/issues/3243) (open), [colibri PR #3245](https://github.com/JustVugg/colibri/pull/3245) (open) | Runtime fix #3106 is in the pin. This patch affects `test-c` on Linux when checks are enabled (by default on x86_64). Retire when the finite and unlimited quota fixtures both run and setup errors fail the test. |
| [`herdr-desktop-nix-cli-link.patch`](herdr-desktop-nix-cli-link.patch) | **Local** — — | remove when packaged bare startup can disable user CLI-link installation including copied bundles. |
| [`hermes-agent-cache-warm-admission-tests.patch`](hermes-agent-cache-warm-admission-tests.patch) | **Tracked** — same runtime issues as [`hermes-agent-cache-warm-admission.patch`](hermes-agent-cache-warm-admission.patch). | Keep these regressions active when verifying removal of the runtime patch. Retire only once upstream tests cover the same cases; update the check selectors and remove the test-patch application together. |
| [`hermes-agent-cache-warm-admission.patch`](hermes-agent-cache-warm-admission.patch) | **Tracked** — [hermes-agent #163794](https://github.com/NousResearch/hermes-agent/issues/163794) (open), [hermes-agent comment on #163794](https://github.com/NousResearch/hermes-agent/issues/163794#issuecomment-7414261849) (open), [hermes-agent #164087](https://github.com/NousResearch/hermes-agent/issues/164087) (open), [hermes-agent #164088](https://github.com/NousResearch/hermes-agent/issues/164088) (open), [hermes-agent #164089](https://github.com/NousResearch/hermes-agent/issues/164089) (open), [hermes-agent #164090](https://github.com/NousResearch/hermes-agent/issues/164090) (open) | Check admission and budget changes across retries, atomic client adoption and attribution, per-attempt cache timing, and stale Nous bearer handling before pool recovery. |
| [`hermes-agent-nix-provider-snapshot.patch`](hermes-agent-nix-provider-snapshot.patch) | **Tracked** — [hermes-agent #156560](https://github.com/NousResearch/hermes-agent/issues/156560) (open), [hermes-agent #158800](https://github.com/NousResearch/hermes-agent/issues/158800) (open), [hermes-agent PR #160409](https://github.com/NousResearch/hermes-agent/pull/160409) (open) | remove when Hermes discovers providers from read-only sources and cleans up on exit or partial copy failure without mutating the source or external link targets. |
| [`hermes-agent-terminal-mise-shims.patch`](hermes-agent-terminal-mise-shims.patch) | **Local** — — | Remove with the resolver substitution when shims regain priority after login and inherited `PATH` repair, before local login snapshots and opted-in background commands. Preserve unmarked sessions and background commands without `restore_login_path`; marked bootstrap failures must not fall back to a non-login shell. |
| [`opencode-nix-cli-stages.patch`](opencode-nix-cli-stages.patch) | **Tracked** — [opencode #68310](https://github.com/anomalyco/opencode/issues/68310) (open), [opencode PR #60683](https://github.com/anomalyco/opencode/pull/60683) (closed), [opencode PR #54979](https://github.com/anomalyco/opencode/pull/54979) (merged `f7ac58f2`), [opencode PR #57321](https://github.com/anomalyco/opencode/pull/57321) (merged `e5e4f4b2`) | The patch base is the default CLI; revalidate if replaced. Remove with the identity substitution only when same-version, architecture and channel rebuilds are isolated and bundled/adopted stages retained. |
| [`opencode-nvim-execution-lifecycle.patch`](opencode-nvim-execution-lifecycle.patch) | **Tracked** — [opencode.nvim #341](https://github.com/nickjvandyke/opencode.nvim/issues/341) (open) | remove when registered execution events update busy/error/idle including interruption. |
| [`prime-agent-background-cell-media.patch`](prime-agent-background-cell-media.patch) | **Tracked** — [prime-agent discussion #4363](https://github.com/PrimeIntellect-ai/prime-agent/discussions/4363) (open), [prime-agent PR #4371](https://github.com/PrimeIntellect-ai/prime-agent/pull/4371) (merged `8728faa5`) | Fix merged after v0.10.7. remove when upstream preserves MP4/WebM background completions through custom-row delivery and loop-to-provider conversion. |
| [`prime-agent-bundled-docs.patch`](prime-agent-bundled-docs.patch) | **Tracked** — [prime-agent discussion #3889](https://github.com/PrimeIntellect-ai/prime-agent/discussions/3889) (open), [prime-agent PR #4403](https://github.com/PrimeIntellect-ai/prime-agent/pull/4403) (merged `7f9e4c30`) | Fix merged after v0.10.7. remove when both no-model/provider diagnostics reference shipped version-matched guidance. |
| [`prime-agent-darwin-tests.patch`](prime-agent-darwin-tests.patch) | **Tracked** — [prime-agent discussion #3497](https://github.com/PrimeIntellect-ai/prime-agent/discussions/3497) (open) | remove when upstream skips the Darwin comparison if the reference is unavailable, or supplies a reliable process-start reference in the Nix sandbox. Native identity and liveness coverage must remain. |
| [`prime-agent-nix-daemon-generation.patch`](prime-agent-nix-daemon-generation.patch) | **Partial** — [prime-agent #704](https://github.com/PrimeIntellect-ai/prime-agent/issues/704) (closed), [prime-agent discussion #3972](https://github.com/PrimeIntellect-ai/prime-agent/discussions/3972) (open) | Remove when admission verifies the packaged executable identity, management can inspect other generations without killing sessions, and shutdown uses the connection it inspected. |
| [`prime-agent-nix-self-update.patch`](prime-agent-nix-self-update.patch) | **Tracked** — [prime-agent discussion #3498](https://github.com/PrimeIntellect-ai/prime-agent/discussions/3498) (open) | remove when every managed update entry refuses before effects while --check remains read-only. |
| [`prime-agent-python-skill-source.patch`](prime-agent-python-skill-source.patch) | **Tracked** — [prime-agent discussion #3971](https://github.com/PrimeIntellect-ai/prime-agent/discussions/3971) (open), [prime-agent PR #4406](https://github.com/PrimeIntellect-ai/prime-agent/pull/4406) (merged `bb7321e5`) | Fix merged after v0.10.7. remove when selected non-project skills import their chosen package_path without weakening project exclusion or dependency checks. |
| [`prime-agent-release-offline.patch`](prime-agent-release-offline.patch) | **Tracked** — [prime-agent discussion #3735](https://github.com/PrimeIntellect-ai/prime-agent/discussions/3735) (open), [prime-agent PR #4397](https://github.com/PrimeIntellect-ai/prime-agent/pull/4397) (merged `7c321d51`) | Fix merged after v0.10.7. remove when release checks use the catalog boolean contract. |

## Inline workarounds

### [`checks/consumers.nix`](../checks/consumers.nix)

- **tmux plugin scripts retain `/usr/bin/env` shebangs; the sandbox has no `/usr/bin/env`.** Needs evidence — —. Remove when nixpkgs patches the plugin script shebangs itself.

### [`flake.nix`](../flake.nix)

- **Crush tests hard-code /tmp instead of using the build's temporary directory.** Tracked — [crush #4242](https://github.com/charmbracelet/crush/issues/4242) (open), [crush PR #4267](https://github.com/charmbracelet/crush/pull/4267) (open), [crush PR #4268](https://github.com/charmbracelet/crush/pull/4268) (open). Remove when upstream isolates each test workspace under the configured temporary directory.
- **Darwin Nheko resolves to insecure olm-3.2.16.** Local — [nheko #1786](https://github.com/Nheko-Reborn/nheko/issues/1786) (open), [nixpkgs PR #334638](https://github.com/NixOS/nixpkgs/pull/334638) (merged `eb9dbcd4`), [nixpkgs PR #338006](https://github.com/NixOS/nixpkgs/pull/338006) (merged `bccb6af5`). Remove when that dependency leaves Nheko's closure or is no longer insecure.

### [`home-manager/modules/core/home-manager.nix`](../home-manager/modules/core/home-manager.nix)

- **Home Manager passes GC options as one launchd argument.** Tracked — [home-manager #7211](https://github.com/nix-community/home-manager/issues/7211) (open). Remove when upstream preserves shell option semantics on Darwin.

### [`home-manager/modules/core/sops.nix`](../home-manager/modules/core/sops.nix)

- **sops-nix may restart the service before Home Manager creates it.** Tracked — [sops-nix comment on #581](https://github.com/Mic92/sops-nix/issues/581#issuecomment-7117471169) (open). Remove when upstream orders sops-nix after reloadSystemd.

### [`home-manager/modules/development/aoe.nix`](../home-manager/modules/development/aoe.nix)

- **Nixpkgs installs Cursor as cursor-agent, not the generic agent.** See [`agent-of-empires-cursor-executable.patch`](agent-of-empires-cursor-executable.patch).

### [`home-manager/modules/development/caveman/blocks.nix`](../home-manager/modules/development/caveman/blocks.nix)

- **upstream copies os.Executable(), losing the Nix wrapper.** See [`caveman-blocks-nix-hooks.patch`](caveman-blocks-nix-hooks.patch).
- **OpenCode 2 needs a compatible adapter and invocation-scoped hints.** See [`caveman-blocks-opencode2.patch`](caveman-blocks-opencode2.patch).
- **the OpenCode profile ignores the effective config root.** See [`caveman-blocks-config-root.patch`](caveman-blocks-config-root.patch).
- **upstream resolves git and python3 from PATH at run time.** Local — —. Remove when the upstream binaries take those paths from their configuration.

### [`home-manager/modules/development/caveman/package.nix`](../home-manager/modules/development/caveman/package.nix)

- **installers persist generation paths and share Claude payloads.** See [`caveman-nix-installer-paths.patch`](caveman-nix-installer-paths.patch).
- **upstream has no package-manager-owned installation mode.** See [`caveman-nix-managed-install.patch`](caveman-nix-managed-install.patch).
- **generated agent registrations retain runtime closure paths.** See [`caveman-nix-registration-paths.patch`](caveman-nix-registration-paths.patch).
- **Hermes ownership readers accept ambiguous YAML and remove later siblings.** See [`caveman-hermes-native-yaml.patch`](caveman-hermes-native-yaml.patch).
- **Hermes Code Mode loses MCP restrictions and can overwrite config.** See [`caveman-hermes-codemode-scope.patch`](caveman-hermes-codemode-scope.patch).
- **standalone OpenCode Shrink runs in the host's launch directory.** See [`caveman-opencode-shrink-workdir.patch`](caveman-opencode-shrink-workdir.patch).
- **runtime tools resolve git and ps through their inherited PATH.** Local — —. Remove when upstream accepts explicit dependency paths. Keep runtime dependencies in the closure and registrations in the profile.

### [`home-manager/modules/development/caveman/runtime.nix`](../home-manager/modules/development/caveman/runtime.nix)

- **Trim-2 misses JSON HTTP 5xx statuses when compressing logs.** See [`caveman-trim2-http-status.patch`](caveman-trim2-http-status.patch).
- **The proxy resolves Git and `ps` through `PATH`; Darwin also needs a packaged `ps`.** Local — —. Remove when upstream takes those paths from its own configuration.
- **The prebuilt companion can discover Hermes independently of the CLI.** Partial — [caveman PR #1565](https://github.com/JuliusBrussee/caveman/pull/1565) (merged `af5c6b08`). Check the companion pin separately: either require explicit JSON without autodiscovery or verify that discovery preserves filters without writing Hermes configuration. No public security repro.

### [`home-manager/modules/development/colibri.nix`](../home-manager/modules/development/colibri.nix)

- **block-scaled cuBLASLt requires CUDA 12.8.** Local — [colibri PR #1896](https://github.com/JustVugg/colibri/pull/1896) (merged `a2ba7b13`), [colibri #2648](https://github.com/JustVugg/colibri/issues/2648) (closed), [colibri PR #2659](https://github.com/JustVugg/colibri/pull/2659) (merged `91a1f8a2`). Remove when upstream automatically disables tensor cores on older toolkits.
- **The launcher applies tier defaults before backend selection, and strict V4 validation rejects launcher settings.** See [`colibri-gpu-launch-defaults.patch`](colibri-gpu-launch-defaults.patch).
- **upstream OpenMP sizing tests depend on the host CPU quota.** See [`colibri-openmp-cgroup-quota.patch`](colibri-openmp-cgroup-quota.patch).
- **test-c is only sandbox-validated on x86_64 Linux.** Local — —. Remove when the remaining supported platforms pass their sandbox checks.

### [`home-manager/modules/development/herdr.nix`](../home-manager/modules/development/herdr.nix)

- **Nix-managed apps must not rewrite user CLI launchers.** See [`herdr-desktop-nix-cli-link.patch`](herdr-desktop-nix-cli-link.patch).

### [`home-manager/modules/development/hermes-agent.nix`](../home-manager/modules/development/hermes-agent.nix)

- **pnpm's macOS clone probe leaves an empty directory in the store.** Tracked — [hermes-agent #150713](https://github.com/NousResearch/hermes-agent/issues/150713) (open), [hermes-agent PR #150967](https://github.com/NousResearch/hermes-agent/pull/150967) (open), [nixpkgs PR #565315](https://github.com/NixOS/nixpkgs/pull/565315) (merged `6fb0b51c`). Remove when Hermes selects the fetcher that excludes virtual-store artifacts.
- **Hermes cannot stage provider directories copied from the read-only store.** See [`hermes-agent-nix-provider-snapshot.patch`](hermes-agent-nix-provider-snapshot.patch).
- **keep-alive renewal can outlast admission or misattribute a 401.** See [`hermes-agent-cache-warm-admission.patch`](hermes-agent-cache-warm-admission.patch).
- **local login profiles can put their tools ahead of inherited shims.** See [`hermes-agent-terminal-mise-shims.patch`](hermes-agent-terminal-mise-shims.patch).
- **PM applies a 0.19.2 patch to nixpkgs' patchelf 0.15.2.** Tracked — [hermes-agent #154275](https://github.com/NousResearch/hermes-agent/issues/154275) (open), [hermes-agent #163584](https://github.com/NousResearch/hermes-agent/issues/163584) (closed), [patchelf PR #672](https://github.com/NixOS/patchelf/pull/672) (merged `3e996dbe`). Remove when upstream selects a compatible patchelf with the header-overlap fix.
- **Upstream omits voice runtime library paths and Linux discovery tools.** Partial — [hermes-agent #150087](https://github.com/NousResearch/hermes-agent/issues/150087) (open), [hermes-agent PR #123742](https://github.com/NousResearch/hermes-agent/pull/123742) (closed). Remove when wrappers expose PortAudio, the driver on Linux CUDA, cuBLAS on x86_64 CUDA, and binutils on Linux.
- **mkStateScript quotes mkdir but not the other state destinations.** Tracked — [hermes-agent #150043](https://github.com/NousResearch/hermes-agent/issues/150043) (open). Remove when upstream quotes every use of both destination roots.
- **launchd starts Hermes and sops independently at login.** Local — —. Remove when upstream gates service startup on its secret provider.
- **Upstream service launchers omit the gateway account's login environment.** Local — [hermes-agent #107296](https://github.com/NousResearch/hermes-agent/issues/107296) (open), [hermes-agent PR #107308](https://github.com/NousResearch/hermes-agent/pull/107308) (open). Remove when the gateway loads that environment and retains the profile and inherited `PATH` entries. Preserve the mise opt-in while the local patch consumes it.
- **Upstream emits `HERMES_HOME` without systemd `Environment` quoting.** Tracked — [hermes-agent #150044](https://github.com/NousResearch/hermes-agent/issues/150044) (open). Remove when both user units quote that assignment and escape literal `%` without changing unrelated entries.
- **upstream extraPlugins uses names its migration checks do not recognize.** Tracked — [hermes-agent #150046](https://github.com/NousResearch/hermes-agent/issues/150046) (open). Remove when upstream installs plugins under their canonical names.
- **Linux needs the stable secret link before reloadSystemd.** Local — —. Remove when upstream preserves this stable secret link and both startup orders.

### [`home-manager/modules/development/omp.nix`](../home-manager/modules/development/omp.nix)

- **stripping runs Bun instead of omp (oven-sh/bun#48405).** Tracked — [bun #48405](https://github.com/oven-sh/bun/issues/48405) (open). Remove when stripping preserves Bun's embedded application.
- **patchelf leaves DT_VERDEF stale after relocation (NixOS/patchelf#664).** Tracked — [patchelf #664](https://github.com/NixOS/patchelf/issues/664) (closed), [patchelf PR #665](https://github.com/NixOS/patchelf/pull/665) (merged `1e31312e`). Remove when the selected patchelf contains the fix from PR #665.

### [`home-manager/modules/development/opencode.nix`](../home-manager/modules/development/opencode.nix)

- **The pinned source ships stale `node_modules` hashes.** Tracked — [opencode PR #66375](https://github.com/anomalyco/opencode/pull/66375) (open). The `x86_64-linux` hash was measured at `67e59247`; both ARM hashes reuse [native run 47454334963](https://github.com/anomalyco/opencode/actions/runs/47454334963) at `612bedeb` with matching dependency inputs and Bun archives. The ARM outputs were not remeasured with the local pruned copy. Remove when the pinned source supplies valid hashes on all supported systems.
- **recursive copies already include nested node_modules.** Tracked — [opencode #65583](https://github.com/anomalyco/opencode/issues/65583) (open), [opencode PR #67110](https://github.com/anomalyco/opencode/pull/67110) (open). Remove when upstream prunes those descendants during installation.
- **Desktop discovers service.json, not service-prod.json.** Tracked — [opencode #60676](https://github.com/anomalyco/opencode/issues/60676) (open), [opencode PR #60683](https://github.com/anomalyco/opencode/pull/60683) (closed). Remove when upstream CLI and clients use the same service registry.
- **native Node modules need libstdc++ at runtime on Linux.** Tracked — [opencode #53210](https://github.com/anomalyco/opencode/issues/53210) (open), [opencode PR #53213](https://github.com/anomalyco/opencode/pull/53213) (closed). Remove when upstream wraps the executable with its compiler runtime.
- **version-only CLI stages collide across Nix builds.** See [`opencode-nix-cli-stages.patch`](opencode-nix-cli-stages.patch).
- **Icon Composer requires Xcode's actool, which is not a Nix build input.** Needs evidence — [opencode #68311](https://github.com/anomalyco/opencode/issues/68311) (closed, not planned). Capture a native Apple Silicon Nix build log without the ICNS substitution before reopening. Keep ICNS until the Darwin derivation builds without host Xcode.
- **upstream stages the CLI outside the directory its Desktop build reads.** Tracked — [opencode #59601](https://github.com/anomalyco/opencode/issues/59601) (open), [opencode PR #59403](https://github.com/anomalyco/opencode/pull/59403) (closed). Remove when upstream's Nix staging matches packages/cli/dist.

### [`home-manager/modules/development/prime-agent.nix`](../home-manager/modules/development/prime-agent.nix)

- **Real-time Trio cancellation tests expire during HTTP/2 initialization on loaded builders.** Tracked — [httpx2 discussion #1230](https://github.com/pydantic/httpx2/discussions/1230) (open), [httpx2 PR #1231](https://github.com/pydantic/httpx2/pull/1231) (merged `fc32b34d`). Remove when the selected nixpkgs `httpcore2` source checks use the virtual-clock fixture. The locked runtime wheels are separate.
- **tyro's completion tests flake on aarch64-darwin.** Needs evidence — [nixpkgs #493873](https://github.com/NixOS/nixpkgs/issues/493873) (closed), [nixpkgs PR #493992](https://github.com/NixOS/nixpkgs/pull/493992) (merged `689486cf`). The guard skips all of tyro's source checks on Darwin. Capture the selected Python 3.12 sandbox failures before publishing or narrowing the skip.
- **tyro's completion tests need `compgen` in the Nix build shell.** Partial — [nixpkgs PR #493992](https://github.com/NixOS/nixpkgs/pull/493992) (merged `689486cf`). This PR skips one test on Python 3.13 and later. Remove the Bash input when the selected recipe provides a shell with `compgen`.
- **installer-funnel and TUI updates ignore Nix ownership.** See [`prime-agent-nix-self-update.patch`](prime-agent-nix-self-update.patch).
- **release checks treat PI_OFFLINE=0 as offline (Discussion #3735).** See [`prime-agent-release-offline.patch`](prime-agent-release-offline.patch).
- **Darwin's /bin/ps probe can fail in the Nix sandbox.** See [`prime-agent-darwin-tests.patch`](prime-agent-darwin-tests.patch).
- **compatible daemons can keep running a previous Nix executable.** See [`prime-agent-nix-daemon-generation.patch`](prime-agent-nix-daemon-generation.patch).
- **login guidance references documents absent from release sources.** See [`prime-agent-bundled-docs.patch`](prime-agent-bundled-docs.patch).
- **name-only imports can bypass the selected non-project skill source.** See [`prime-agent-python-skill-source.patch`](prime-agent-python-skill-source.patch).
- **background-cell completions drop supported videos (Discussion #4363).** See [`prime-agent-background-cell-media.patch`](prime-agent-background-cell-media.patch).
- **this wall-clock test flakes under sandbox load.** Needs evidence — [prime-agent PR #2661](https://github.com/PrimeIntellect-ai/prime-agent/pull/2661) (merged `fd642a4b`). The PR fixed idle-window logic, not the wall-clock test. Capture a timed-out run before reporting this test separately.

### [`home-manager/modules/editors/neovim.nix`](../home-manager/modules/editors/neovim.nix)

- **pinned OpenCode emits execution lifecycle events, not session.status.** See [`opencode-nvim-execution-lifecycle.patch`](opencode-nvim-execution-lifecycle.patch).

### [`home-manager/modules/programs/himalaya.nix`](../home-manager/modules/programs/himalaya.nix)

- **Home Manager joins credential argv without shell quoting.** Tracked — [home-manager #10209](https://github.com/nix-community/home-manager/issues/10209) (open). Remove when its Himalaya renderer preserves command arguments.

## Additional compatibility and open follow-ups

- **OpenCode Desktop Darwin signing** — Tracked; [opencode #68309](https://github.com/anomalyco/opencode/issues/68309) (open), [opencode PR #68334](https://github.com/anomalyco/opencode/pull/68334) (open), [opencode PR #63002](https://github.com/anomalyco/opencode/pull/63002) (merged `cd0d037d`). Require the Electron fuses and a valid ad hoc bundle signature on Apple Silicon; do not disable fuses to avoid the sigtool error.
- **OpenCode reply image navigation** — Needs evidence; [opencode PR #68452](https://github.com/anomalyco/opencode/pull/68452) introduced arrow navigation and [#58295](https://github.com/anomalyco/opencode/issues/58295) tracks the broader gallery request. The gallery collects mounted thumbnails only; verify navigation across unmounted rows in a long reply before reporting that case. No local patch.
- **OpenCode Blocks recommendations in Code Mode** — [Blocks](caveman-blocks-opencode2.patch) appends hints to text `output`, falling back to `content` for other result shapes. Scripts that prefer structured `output` may not see that hint. A durable call resumed in another process cannot reuse its process-local hint. Blocks does not rewrite the command or its original output; it annotates the delivered result.
- **Hermes Labs Copilot lock eviction** — Tracked; [hermes-labs-plugins #107](https://github.com/NousResearch/hermes-labs-plugins/issues/107) (open), [hermes-labs-plugins PR #113](https://github.com/NousResearch/hermes-labs-plugins/pull/113) (open). Remove the flake pin only when live holders and waiters share one lock and the locked integration still passes.
- **sops-nix Darwin launchd ordering** — Partial; [sops-nix #997](https://github.com/Mic92/sops-nix/issues/997) (open). Confirm safe unload/reload on the supported macOS versions and retain fail-fast decryption.
- **OMP packaged addon library lookup** — Local; [oh-my-pi PR #9127](https://github.com/can1357/oh-my-pi/pull/9127) (merged `f15bb35d`), [oh-my-pi PR #12946](https://github.com/can1357/oh-my-pi/pull/12946) (merged `b25c141b`). On Linux, remove the main executable's `DT_NEEDED` addition and the worker's `OMP_NATIVE_LIBRARY_PATH` default only when both paths resolve their compiler runtime dependencies without them.
- **Prime Agent packaged Python wheels and offline kernel** — Local; —. Keep the lock-matched wheels until the upstream package supplies an equivalent hermetic kernel dependency set.
- **Prime Agent pinned production catalogs** — Local; [prime-agent PR #3372](https://github.com/PrimeIntellect-ai/prime-agent/pull/3372) (merged `f220e19a`). Select an official bundle with suitable catalogs before dropping the independent catalog pin.
- **Himalaya implicit Maildir for native API accounts** — Local; —. Retire when the upstream renderer models native API backends without synthesizing Maildir and still preserves explicit Maildir.
