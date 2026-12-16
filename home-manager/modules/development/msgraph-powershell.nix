{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.modules.development.msgraphPowershell;
  system = pkgs.stdenv.hostPlatform.system;

  # Module nupkgs bundle Microsoft.Graph.Core.dll, so no separate Core package
  # is needed. Calendar cmdlets live in Microsoft.Graph.Calendar, not Users.
  moduleSet = pkgs.stdenvNoCC.mkDerivation {
    pname = "msgraph-powershell-modules";
    version = "2.42.0";
    srcs = [
      (pkgs.fetchurl {
        url = "https://www.powershellgallery.com/api/v2/package/Microsoft.Graph.Authentication";
        hash = "sha256-Jbcw1CLJ/UHhBUPtUkeUoWpQGtR9MA37uOqGHDDzuAI=";
      })
      (pkgs.fetchurl {
        url = "https://www.powershellgallery.com/api/v2/package/Microsoft.Graph.Users";
        hash = "sha256-S1XGvB8rt4erhXClD3lbilzJ9Oxgr2S+gCXb0jI3mlk=";
      })
      (pkgs.fetchurl {
        url = "https://www.powershellgallery.com/api/v2/package/Microsoft.Graph.Calendar";
        hash = "sha256-spiUkpnZAOjGYpqGQPZOfmPNR1Q3eo1eQRQvuCFjgCA=";
      })
    ];
    nativeBuildInputs = [ pkgs.unzip ];
    dontUnpack = true;

    buildPhase = ''
      runHook preBuild
      mkdir -p "$out/share/powershell/Modules"
      for src in $srcs; do
        dir=$(mktemp -d)
        unzip -q "$src" -d "$dir"
        manifest=$(find "$dir" -maxdepth 1 -name '*.psd1' -print -quit)
        cp -r "$dir" "$out/share/powershell/Modules/$(basename "$manifest" .psd1)"
        rm -rf "$dir"
      done
      runHook postBuild
    '';

    installPhase = "true";
  };
in
{
  options.modules.development.msgraphPowershell = {
    enable = lib.mkEnableOption "Microsoft Graph PowerShell SDK";

    package = lib.mkOption {
      type = lib.types.package;
      default = moduleSet;
      defaultText = lib.literalExpression "built-in module set";
      description = "Derivation containing the Microsoft.Graph PowerShell modules.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [
      pkgs.powershell
      cfg.package
    ];
    home.sessionVariables.PSModulePath = "\${PSModulePath}:${cfg.package}/share/powershell/Modules";
    warnings = lib.optional (
      system != "aarch64-darwin" && system != "x86_64-darwin"
    ) "msgraphPowershell: untested on ${system}";
  };
}
