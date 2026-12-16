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
  mkOpencodePackage =
    package:
    if package != null then
      package.overrideAttrs (previousAttrs: {
        # Preserve the service config and TUI state of existing Home Manager installs.
        env = (previousAttrs.env or { }) // {
          OPENCODE_CHANNEL = "latest";
        };
      })
    else
      null;

  mkDesktopPackage =
    let
      desktop = inputs.opencode.packages.${system}.opencode-desktop or null;
      # Workaround: the selected Cargo.lock advances Rune before the hash updater does.
      # Remove when the upstream hashes cover the selected Rune revision.
      desktopHashOverride =
        lib.optionalAttrs ((inputs.opencode.rev or null) == "1af00716a60164ac767e76af1b596639608b3dff")
          {
            desktopHashes =
              let
                upstream = (builtins.fromJSON (builtins.readFile "${inputs.opencode}/nix/hashes.json")).desktop;
              in
              upstream
              // {
                cargoGit = upstream.cargoGit // {
                  "https://github.com/anomalyco/rune#0fcc146b31a428d2c8cae604830141735214be5a" =
                    "sha256-SbdfgPLmMY7SHXGUSJlHUqDuPlekf9YF9y+tvGvm09c=";
                };
              };
          };
    in
    if cfg.opencodePackage != null && desktop != null then
      (desktop.override ({ opencode = cfg.opencodePackage; } // desktopHashOverride)).overrideAttrs
        (previousAttrs: {
          patches =
            (previousAttrs.patches or [ ])
            # Workaround: adopted Nix CLI wrappers exec into the store, hiding their stage.
            ++ lib.optional pkgs.stdenv.hostPlatform.isLinux ../../../patches/opencode-nix-cli-stages.patch
            # Keep CLI installation independent of the copied macOS bundle.
            ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin ../../../patches/opencode-nix-managed-cli.patch;
          env =
            previousAttrs.env
            // {
              # Match the CLI's retained Home Manager channel.
              OPENCODE_RUNE_SERVICE_FILE = "service.json";
            }
            // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
              OPENCODE_NIX_STORE_DIR = builtins.storeDir;
            }
            // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
              OPENCODE_NIX_MANAGED_CLI = "1";
            };
        })
    else
      null;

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

    opencodePackage =
      (config.modules.core.lib.mkOptionalPackageOption {
        default = inputs.opencode.packages.${system}.default or null;
        defaultText = lib.literalExpression "inputs.opencode.packages.\${system}.default";
        description = ''
          OpenCode v2 TUI and CLI package using the upstream source build environment.
          The selected package retains the Home Manager service and TUI state namespace.
        '';
        example = lib.literalExpression "inputs.opencode.packages.\${system}.default";
      })
      // {
        apply = mkOpencodePackage;
      };

    desktopPackage = config.modules.core.lib.mkOptionalPackageOption {
      default = null;
      defaultText = lib.literalExpression "null";
      description = "OpenCode Desktop package";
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
