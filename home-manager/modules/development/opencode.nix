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
  upstreamOpencodePackage = inputs.opencode.packages.${system}.default or null;
  baseOpencodePackage =
    if upstreamOpencodePackage == null then
      null
    else
      upstreamOpencodePackage.overrideAttrs (previousAttrs: {
        node_modules = previousAttrs.node_modules.overrideAttrs (dependencyAttrs: {
          # Workaround: recursive copies already include nested node_modules.
          # Remove when upstream prunes those descendants during installation.
          installPhase =
            let
              copy = ''find . -type d -name node_modules -exec cp -R --parents {} $out \;'';
            in
            assert lib.assertMsg (lib.hasInfix copy dependencyAttrs.installPhase)
              "OpenCode dependency installation changed; refresh the Nix workaround";
            lib.replaceStrings
              [ copy ]
              [ ''find . -type d -name node_modules -prune -exec cp -R --parents {} $out \;'' ]
              dependencyAttrs.installPhase;
        });
      });

  mkOpencodePackage =
    package:
    if package != null then
      let
        compiledPackage = package.overrideAttrs (previousAttrs: {
          # Workaround: Desktop discovers service.json, not service-prod.json.
          # Remove when upstream CLI and clients use the same service registry.
          env = (previousAttrs.env or { }) // {
            OPENCODE_CHANNEL = "latest";
          };
        });
      in
      if pkgs.stdenv.hostPlatform.isLinux then
        pkgs.symlinkJoin (
          {
            name = compiledPackage.name;
            paths = [ compiledPackage ];
            # Desktop validates the copied CLI as a native executable.
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            # Workaround: native Node modules need libstdc++ at runtime on Linux.
            # Remove when upstream wraps the executable with its compiler runtime.
            postBuild = ''
              # Own bin even when a selected package links that directory elsewhere.
              rm -rf "$out/bin"
              mkdir "$out/bin"
              cp -rs "${compiledPackage}/bin/." "$out/bin/"
              for executable in "$out"/bin/*; do
                if [ "$executable" != "$out/bin/opencode" ] \
                  && [ "$executable" -ef "$out/bin/opencode" ]; then
                  rm "$executable"
                  ln -s opencode "$executable"
                fi
              done
              rm "$out/bin/opencode"
              makeBinaryWrapper "${compiledPackage}/bin/opencode" "$out/bin/opencode" \
                --prefix LD_LIBRARY_PATH : ${pkgs.stdenv.cc.cc.lib}/lib
            '';
            passthru =
              (compiledPackage.passthru or { })
              // lib.filterAttrs (
                name: _:
                builtins.elem name [
                  "env"
                  "node_modules"
                  "patches"
                  "src"
                ]
              ) compiledPackage
              // {
                inherit compiledPackage;
              };
            inherit (compiledPackage) meta;
          }
          // lib.filterAttrs (
            name: _:
            builtins.elem name [
              "pname"
              "version"
            ]
          ) compiledPackage
        )
      else
        compiledPackage
    else
      null;

  mkDesktopPackage =
    let
      desktop = inputs.opencode.packages.${system}.opencode-desktop or null;
      # Workaround: the selected Cargo.lock advances Rune before the hash updater does.
      # Remove when the upstream hashes cover the selected Rune revision.
      desktopHashOverride =
        lib.optionalAttrs ((inputs.opencode.rev or null) == "b083f86ea60060b0c450abfdef9dda78c3eb6fb7")
          {
            desktopHashes =
              let
                upstream = (builtins.fromJSON (builtins.readFile "${inputs.opencode}/nix/hashes.json")).desktop;
              in
              upstream
              // {
                cargoGit = upstream.cargoGit // {
                  "https://github.com/anomalyco/rune#42be125de005a3666ccc7a9fbae7d7df6c8b1bcb" =
                    "sha256-9BckZSsZIN+ZMYjxYniZ4HHC0xX0gHpywwH79bA4wLc=";
                };
              };
          };
    in
    if cfg.opencodePackage != null && desktop != null then
      (desktop.override ({ opencode = cfg.opencodePackage; } // desktopHashOverride)).overrideAttrs
        (previousAttrs: {
          # Workaround: version-only CLI stages collide across Nix builds.
          # Remove the patch and build identity together when upstream isolates
          # same-version rebuilds and retains both bundled and adopted stages.
          patches =
            (previousAttrs.patches or [ ])
            ++ [ ../../../patches/opencode-nix-cli-stages.patch ]
            # Keep CLI installation independent of the copied macOS bundle.
            ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin ../../../patches/opencode-nix-managed-cli.patch;
          env =
            (previousAttrs.env or { })
            // {
              OPENCODE_NIX_CLI_IDENTITY = builtins.baseNameOf (toString cfg.opencodePackage);
            }
          // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
            OPENCODE_NIX_MANAGED_CLI = "1";
          };
          # Workaround: upstream's darwin desktop build spawns libtool from zig's
          # ghostty-vt step without providing cctools (upstream PR #70251).
          # Remove when upstream adds cctools to the desktop darwin nativeBuildInputs.
          nativeBuildInputs = (previousAttrs.nativeBuildInputs or [ ])
            ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin pkgs.cctools;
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
        default = baseOpencodePackage;
        defaultText = lib.literalExpression "inputs.opencode.packages.\${system}.default";
        description = ''
          OpenCode v2 TUI and CLI package using the upstream source build environment.
          The selected package receives the shared-service and Linux runtime adjustments.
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
