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
  mkDesktopPackage =
    let
      desktop = upstreamPackages.opencode-desktop or null;
      cliChannel = cfg.opencodePackage.env.OPENCODE_CHANNEL or null;
      upstreamChannel = upstreamCli.env.OPENCODE_CHANNEL or null;
      # Workaround: the pinned Desktop hash table lacks the Rune revision in Cargo.lock.
      # Remove when the selected source includes that revision's hash.
      desktopHashOverride =
        lib.optionalAttrs ((inputs.opencode.rev or null) == "11c56528996f4b74705e9bcaf8dae9c6f9f32a80")
          {
            desktopHashes =
              let
                upstream = (builtins.fromJSON (builtins.readFile "${inputs.opencode}/nix/hashes.json")).desktop;
              in
              upstream
              // {
                cargoGit = upstream.cargoGit // {
                  "https://github.com/anomalyco/rune#d2a013388cea7e5d9e11986ecf7d385a30f89bba" =
                    "sha256-LSGuR7BaWhGwXPQrp8Ye7U8we7MhhYfPPDenDn3m1Ag=";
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
      default = patchedCli;
      description = "Pinned OpenCode package for the managed Neovim terminal.";
    };

    neovimPrivateDatabase = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      internal = true;
      readOnly = true;
      # The editor scope endpoint is only guaranteed in the pinned, patched CLI.
      # Keep the fallback's execution claims separate from those of the ordinary daemon.
      default =
        if
          cfg.neovimPackage != null
          && (cfg.opencodePackage == null || cfg.opencodePackage.outPath != cfg.neovimPackage.outPath)
        then
          "opencode-neovim-${cfg.neovimPackage.env.OPENCODE_VERSION}.db"
        else
          null;
      description = "Versioned database for the private Neovim daemon, or null to use the ordinary daemon.";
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
