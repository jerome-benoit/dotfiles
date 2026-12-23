{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.modules.development.opencode;
  system = pkgs.stdenv.hostPlatform.system;
  upstreamPackages = inputs.opencode.packages.${system} or { };
  upstreamCli = upstreamPackages.default or null;
  patchedCli =
    if upstreamCli == null then
      null
    else
      upstreamCli.overrideAttrs (previousAttrs: {
        patches = (previousAttrs.patches or [ ]) ++ [ ../../../patches/opencode-neovim-editor-lock.patch ];
      });
  neovimCli =
    if
      patchedCli == null
      || (cfg.opencodePackage != null && cfg.opencodePackage.outPath == patchedCli.outPath)
    then
      patchedCli
    else
      # OpenCode elects one daemon per channel. The fallback needs its own
      # registration and database, not one standalone process per editor.
      patchedCli.overrideAttrs (previousAttrs: {
        patches = previousAttrs.patches ++ [ ../../../patches/opencode-nix-neovim-service.patch ];
        env = previousAttrs.env // {
          OPENCODE_CHANNEL = "neovim-${previousAttrs.env.OPENCODE_VERSION}";
        };
      });
  mkDesktopPackage =
    let
      desktop = upstreamPackages.opencode-desktop or null;
      cliChannel = cfg.opencodePackage.env.OPENCODE_CHANNEL or null;
      upstreamChannel = upstreamCli.env.OPENCODE_CHANNEL or null;
      # Workaround: the pinned Desktop hash table lacks the Rune revision in Cargo.lock.
      # Remove when the selected source includes that revision's hash.
      desktopHashOverride =
        lib.optionalAttrs ((inputs.opencode.rev or null) == "325012a1f9dba4c89d2adf9e713eec84a1932e67")
          {
            desktopHashes =
              let
                upstream = (builtins.fromJSON (builtins.readFile "${inputs.opencode}/nix/hashes.json")).desktop;
              in
              upstream
              // {
                cargoGit = upstream.cargoGit // {
                  "https://github.com/anomalyco/rune#591bc516d500b169855c176a50eab40f38c11dec" =
                    "sha256-uohehumJeJS1fUV3nCdQYwJjmxa/8ZgfVw/RaGyNfJ0=";
                };
              };
          };
    in
    if cfg.opencodePackage == null || desktop == null then
      null
    else if cliChannel == null || cliChannel != upstreamChannel then
      throw "OpenCode Desktop: set modules.development.opencode.desktopPackage to match the selected CLI, or disable enableDesktop. The generated package requires the upstream CLI channel."
    else
      (desktop.override ({ opencode = cfg.opencodePackage; } // desktopHashOverride)).overrideAttrs
        (previousAttrs: {
          nativeBuildInputs =
            (previousAttrs.nativeBuildInputs or [ ])
            # Workaround: upstream nix/desktop.nix only adds cctools.libtool on Darwin,
            # but libghostty-vt's libsystem_override.sh invokes xcrun nmedit.
            # Remove when upstream provides nmedit in opencode-desktop's Darwin nativeBuildInputs.
            ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin (
              pkgs.runCommandLocal "cctools-nmedit" { } ''
                mkdir -p "$out/bin"
                ln -s ${lib.getExe' pkgs.cctools "nmedit"} "$out/bin/nmedit"
              ''
            );
          patches =
            (previousAttrs.patches or [ ])
            # Preserve adopted stages when the process executable resolves into the Nix store.
            ++ lib.optional pkgs.stdenv.hostPlatform.isLinux ../../../patches/opencode-nix-cli-stages.patch
            # Policy: Home Manager owns CLI installation on macOS.
            ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin ../../../patches/opencode-nix-managed-cli.patch;
          env =
            previousAttrs.env
            // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
              OPENCODE_NIX_STORE_DIR = builtins.storeDir;
            }
            // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
              OPENCODE_NIX_MANAGED_CLI = "1";
            };
        });

  optionalPackages = config.modules.core.lib.mkOptionalPackages [
    {
      package = cfg.opencodePackage;
      warning = "opencode: TUI and CLI package not available for system ${system}";
    }
    {
      package = cfg.desktopPackage;
      enabled = cfg.enableDesktop;
      warning = "opencode: Desktop package not available for system ${system}";
    }
  ];
in
{
  options.modules.development.opencode = {
    enable = lib.mkEnableOption "OpenCode configuration";

    enableDesktop = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether to enable OpenCode Desktop integration";
    };

    opencodePackage = config.modules.core.lib.mkOptionalPackageOption {
      default = patchedCli;
      defaultText = lib.literalExpression "inputs.opencode.packages.\${system}.default # patched for Neovim pairing";
      description = "OpenCode v2 TUI and CLI package";
      example = lib.literalExpression "inputs.opencode.packages.\${system}.default";
    };

    neovimPackage = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      internal = true;
      readOnly = true;
      default = neovimCli;
      description = "Pinned OpenCode package and daemon channel for the managed Neovim terminal.";
    };

    desktopPackage = config.modules.core.lib.mkOptionalPackageOption {
      default = null;
      defaultText = lib.literalExpression "null";
      description = ''
        OpenCode Desktop package. The generated default requires a CLI that declares
        the upstream channel. Supply a matching Desktop package for a different CLI channel.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    modules.development.opencode.desktopPackage = lib.mkIf cfg.enableDesktop (
      lib.mkDefault mkDesktopPackage
    );

    home.packages = optionalPackages.packages;
    warnings = optionalPackages.warnings;
  };
}
