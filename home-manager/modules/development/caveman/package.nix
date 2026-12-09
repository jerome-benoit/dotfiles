{
  lib,
  pkgs,
  stdenvNoCC,
  fetchurl,
  fetchzip,
  nodejs_22,
  makeWrapper,
  pnpm_10,
  pnpmConfigHook,
  fetchPnpmDeps,
  git,
  bash,
  callPackage,
  src,
  registrationProfile ? null,
}:
let
  pins = (import ../pins { inherit lib fetchurl fetchzip; }).caveman;
  upstreamCli = lib.importJSON "${src}/packages/cli/package.json";
  date = src.lastModifiedDate or "19700101000000";
  formattedDate = "${builtins.substring 0 4 date}-${builtins.substring 4 2 date}-${builtins.substring 6 2 date}";
  version = "${upstreamCli.version}-unstable-${formattedDate}+${src.shortRev}";
  pnpmWorkspaces = [ "@caveman-ai/cli" ];
  runtime = callPackage ./runtime.nix { inherit pins src; };
  installerSource = stdenvNoCC.mkDerivation {
    pname = "caveman-installer-source";
    inherit version src;
    # Workaround: installers persist generation paths and share Claude payloads.
    # Upstream --hook-node does not provide private runtimes or profile ownership.
    # Remove when upstream supports durable private paths and isolated ownership.
    patches = [
      # Policy: preserve existing settings modes; new files use 0600.
      ../../../../patches/caveman-installer-settings-permissions.patch
      ../../../../patches/caveman-nix-installer-paths.patch
      # Policy: OPENCODE_CONFIG_DIR overrides must be raw absolute paths.
      # Remove both root patches when the pinned upstream sources enforce this contract.
      ../../../../patches/caveman-installer-config-root.patch
    ];
    dontBuild = true;
    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      cp -r . "$out/"
      runHook postInstall
    '';
  };
  registrationSetup = ''
    if [ -z "''${CAVEMAN_REGISTRATION_ROOT:-}" ]; then
      ${lib.optionalString (registrationProfile != null) ''
        export CAVEMAN_REGISTRATION_ROOT=${lib.escapeShellArg (toString registrationProfile)}
      ''}
      if [ -z "''${CAVEMAN_REGISTRATION_ROOT:-}" ]; then
        case "$0" in
          /*) registrationLauncher="$0" ;;
          *) registrationLauncher="$PWD/$0" ;;
        esac
        registrationRoot=""
        case "$registrationLauncher" in
          /nix/store/*) ;;
          */bin/*) registrationRoot="''${registrationLauncher%/bin/*}" ;;
          */lib/caveman/node|*/lib/caveman/bash)
            registrationRoot="''${registrationLauncher%/lib/caveman/*}"
            ;;
        esac
        if [ -n "$registrationRoot" ] \
          && [ -x "$registrationRoot/lib/caveman/node" ] \
          && [ -f "$registrationRoot/lib/caveman/dist/index.js" ]; then
          export CAVEMAN_REGISTRATION_ROOT="$registrationRoot"
        fi
      fi
    fi
  '';
  cliPackage = stdenvNoCC.mkDerivation {
    pname = "caveman-cli";
    inherit version src;

    nativeBuildInputs = [
      nodejs_22
      pnpm_10
      pnpmConfigHook
    ];
    strictDeps = true;
    doCheck = true;
    __darwinAllowLocalNetworking = stdenvNoCC.hostPlatform.isDarwin;
    inherit pnpmWorkspaces;
    pnpmDeps = fetchPnpmDeps {
      pname = "caveman";
      inherit src;
      pnpm = pnpm_10;
      inherit pnpmWorkspaces;
      fetcherVersion = 5;
      hash = pins.pnpmDepsHash;
    };

    # Workaround: upstream has no package-manager-owned installation mode.
    # Remove when it can disable all executable installation and self-update paths.
    patches = [
      ../../../../patches/caveman-nix-managed-install.patch
      # Workaround: generated agent registrations retain runtime closure paths.
      # Remove when upstream separates execution from durable registration paths.
      ../../../../patches/caveman-nix-registration-paths.patch
      # Workaround: Hermes ownership readers accept ambiguous YAML and remove later siblings.
      # Remove when upstream validates owned values strictly and restores only those values.
      ../../../../patches/caveman-hermes-native-yaml.patch
      # Workaround: Hermes Code Mode loses MCP restrictions and can overwrite config.
      # Remove when CLI launch and discovery honor Hermes MCP filters and refuse unsafe writeback.
      ../../../../patches/caveman-hermes-codemode-scope.patch
      # Workaround: standalone OpenCode Shrink runs in the host's launch directory.
      # Remove when both plugin APIs pass the served project directory to Shrink.
      ../../../../patches/caveman-opencode-shrink-workdir.patch
      # Policy: validate OpenCode's effective local route and require absolute config roots.
      # Remove when the pinned CLI enforces both contracts without the patch.
      ../../../../patches/caveman-cli-config-root.patch
    ];

    buildPhase = ''
      runHook preBuild
      # The CLI generates its binary catalog from this release, not its npm version.
      test "$(cat packages/cli/BINARY_RELEASE)" = "bin-v${pins.runtimeVersion}"
      read -r blocksRelease _ < packages/cli/BLOCKS_RELEASE
      test "$blocksRelease" = "v${pins.blocks.version}"
      pnpm --dir packages/cli run build
      runHook postBuild
    '';

    checkPhase = ''
      runHook preCheck
      node --test --test-name-pattern='^OpenCode (Code Mode keeps the literal config root|V2 Code Mode discovers)' ./packages/cli/tests/codemode.runtime.mjs
      CAVEMAN_TEST_SHELL=${lib.getExe bash} \
        node --test --test-name-pattern='^(disable opencode (restores relative XDG|clears Auto only)|doctor (and Shrink follow their OpenCode install roots|refuses an OpenCode 2 migration into its restored config target|flags an opencode install that predates the opencode-go route|repairs missing OpenCode 1 MCP)|enable/status/disable opencode preserves and routes OpenCode 2)' ./packages/cli/tests/native-enable.runtime.mjs
      CAVEMAN_TEST_SHELL=${lib.getExe bash} \
        node --test --test-name-pattern='^(doctor opencode checks the selected port|native OpenCode attests the effective listener)' ./packages/cli/tests/modules-apply.runtime.mjs
      node --test --test-name-pattern='^wrap opencode routes compression only with request-scoped recovery proof' ./packages/cli/tests/wrap.runtime.mjs
      runHook postCheck
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p "$out/lib/caveman" "$out/share/doc/caveman"
      cp -r packages/cli/dist packages/cli/package.json "$out/lib/caveman/"
      cp packages/cli/{LICENSE,NOTICE,README.md} "$out/share/doc/caveman/"
      runHook postInstall
    '';
  };
in
stdenvNoCC.mkDerivation {
  pname = "caveman";
  inherit version;
  dontUnpack = true;
  dontBuild = true;
  nativeBuildInputs = [ makeWrapper ];
  strictDeps = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/lib/caveman" "$out/bin" "$out/share/doc/caveman"
    # Keep CLI files in the assembled runtime tree for relative resource paths.
    cp -r ${cliPackage}/lib/caveman/. "$out/lib/caveman/"
    cp -r ${cliPackage}/share/doc/caveman/. "$out/share/doc/caveman/"
    ln -s ${installerSource} "$out/lib/caveman/source"
    for executable in ${runtime}/bin/*; do
      name="$(basename "$executable")"
      if [ "$name" != caveman-proxy ] && [ "$name" != caveman-blocks ]; then
        ln -s "$executable" "$out/bin/$name"
      fi
    done
    # Workaround: runtime tools resolve git and ps through their inherited PATH.
    # Remove when upstream accepts explicit dependency paths.
    # Keep runtime dependencies in the closure and registrations in the profile.
    launcherArgs=(
      --prefix PATH : "$out/bin:${
        lib.makeBinPath (
          [
            runtime
            git
            nodejs_22
          ]
          ++ lib.optionals stdenvNoCC.hostPlatform.isDarwin [ pkgs.darwin.ps ]
        )
      }"
      --set CAVEMAN_NIX_MANAGED 1
      --set-default DO_NOT_TRACK 1
      --set-default CAVEMAN_TELEMETRY 0
      --set CAVEMAN_PROXY_BIN "$out/bin/caveman-proxy"
      --set CAVEMAN_ENGINE_BIN ${runtime}/bin/caveman-engine
      --set CAVEMAN_MCP_BIN ${runtime}/bin/caveman-mcp
      --set CAVEMEM_BIN ${runtime}/bin/cavemem
      --set CAVEMAN_BROWSE_BIN ${runtime}/bin/caveman-browse
      --set CAVEMAN_SHRINK_BIN ${runtime}/bin/caveman-shrink
      --set CAVEMAN_BLOCKS_BIN ${runtime}/bin/caveman-blocks
      --run ${lib.escapeShellArg registrationSetup}
    )
    makeWrapper ${lib.getExe nodejs_22} "$out/bin/caveman" \
      "''${launcherArgs[@]}" --add-flags "$out/lib/caveman/dist/index.js"
    makeWrapper ${lib.getExe nodejs_22} "$out/bin/caveman-install" \
      "''${launcherArgs[@]}" --add-flags "${installerSource}/installer/install.js"
    makeWrapper ${lib.getExe nodejs_22} "$out/lib/caveman/node" "''${launcherArgs[@]}"
    makeWrapper ${lib.getExe bash} "$out/lib/caveman/bash" \
      "''${launcherArgs[@]}" --prefix PATH : ${
        lib.makeBinPath [
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.gnused
        ]
      }
    makeWrapper ${runtime}/bin/caveman-proxy "$out/bin/caveman-proxy" "''${launcherArgs[@]}"
    makeWrapper ${runtime}/bin/caveman-blocks "$out/bin/caveman-blocks" "''${launcherArgs[@]}"
    ln -s caveman "$out/bin/cave"
    runHook postInstall
  '';

  passthru = {
    inherit
      cliPackage
      runtime
      installerSource
      registrationProfile
      ;
    inherit (src) rev;
  };

  meta = {
    description = "Caveman CLI with its complete local compression, proxy, memory, browsing and Blocks runtime";
    homepage = "https://github.com/JuliusBrussee/caveman";
    license = lib.licenses.asl20;
    mainProgram = "caveman";
    sourceProvenance = with lib.sourceTypes; [
      fromSource
      binaryNativeCode
    ];
    platforms = [
      "aarch64-darwin"
      "aarch64-linux"
      "x86_64-linux"
    ];
  };
}
