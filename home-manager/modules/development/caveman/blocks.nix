{
  lib,
  buildGoModule,
  stdenvNoCC,
  makeWrapper,
  git,
  python3,
  pins,
}:
let
  nativePackage = buildGoModule {
    pname = "caveman-blocks";
    inherit (pins) version src vendorHash;
    subPackages = [ "cmd/caveman-blocks" ];
    env.CGO_ENABLED = "0";
    ldflags = [
      "-s"
      "-w"
      "-X main.version=${pins.version}"
    ];
    nativeCheckInputs = [
      git
      python3
    ];
    # Workaround: the wall-clock hook budget flakes on loaded Darwin builders.
    # Remove when upstream replaces the fixed timing assertion with reliable checks.
    checkFlags = lib.optionals stdenvNoCC.hostPlatform.isDarwin [
      "-skip=^TestHookConfigBounded$"
    ];

    patches = [
      # Workaround: upstream copies os.Executable(), losing the Nix wrapper.
      # Remove when upstream preserves managed hook launchers and their refresh.
      ../../../../patches/caveman-blocks-nix-hooks.patch
      # Workaround: OpenCode 2 needs a compatible adapter and invocation-scoped hints.
      # Remove when upstream supports both APIs, invocation-scoped hints
      # and location-relative workdirs.
      ../../../../patches/caveman-blocks-opencode2.patch
      # Workaround: the OpenCode profile ignores the effective config root.
      # Remove when detection and install/status/uninstall share the override,
      # XDG, and home precedence, refuse relative effective roots without writes,
      # and preserve foreign files, alternate roots, and stable launcher targets.
      ../../../../patches/caveman-blocks-config-root.patch
    ];

    preCheck = ''
      unset OPENCODE_CONFIG_DIR XDG_CONFIG_HOME
    '';
    postCheck = ''
      go test ./internal/hook
      go test -tags=e2e ./cmd/caveman-blocks -run '^TestE2E/hooks$' -count=1
    '';

    postInstall = ''
      for name in LICENSE NOTICE; do
        install -Dm644 "$name" "$out/share/licenses/caveman-blocks/$name"
      done
      for dependency in github.com/pelletier/go-toml/v2 github.com/spf13/pflag; do
        install -Dm644 "vendor/$dependency/LICENSE" \
          "$out/share/licenses/caveman-blocks/$dependency/LICENSE"
      done
    '';

    meta = {
      description = "Caveman Blocks reusable scripts and coding-agent hooks";
      homepage = "https://github.com/caveman-ai/blocks";
      license = lib.licenses.asl20;
      mainProgram = "caveman-blocks";
      platforms = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
    };
  };
in
stdenvNoCC.mkDerivation {
  pname = "caveman-blocks";
  inherit (pins) version;
  dontUnpack = true;
  dontBuild = true;
  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin"
    ln -s ${nativePackage}/share "$out/share"
    # Workaround: upstream resolves git and python3 from PATH at run time.
    # Remove when the upstream binaries take those paths from their configuration.
    makeWrapper ${nativePackage}/bin/caveman-blocks "$out/bin/caveman-blocks" \
      --prefix PATH : ${
        lib.makeBinPath [
          git
          python3
        ]
      } \
      --set CAVEMAN_NIX_MANAGED 1 \
      --set CAVEMAN_BLOCKS_NIX_WRAPPER "$out/bin/caveman-blocks" \
      --set-default DO_NOT_TRACK 1 \
      --set-default CAVEMAN_TELEMETRY 0
    runHook postInstall
  '';

  passthru = { inherit nativePackage; };
  inherit (nativePackage) meta;
}
