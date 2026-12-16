{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.modules.development.msgraph;
  version = "2.42.0";

  # Authentication bundles Microsoft.Graph.Core.dll; Users and Calendar depend
  # on it. Calendar cmdlets live in Microsoft.Graph.Calendar, not Users.
  moduleSet = pkgs.stdenvNoCC.mkDerivation {
    pname = "microsoft-graph-powershell-modules";
    inherit version;
    srcs = [
      (pkgs.fetchurl {
        url = "https://www.powershellgallery.com/api/v2/package/Microsoft.Graph.Authentication/${version}";
        hash = "sha256-Jbcw1CLJ/UHhBUPtUkeUoWpQGtR9MA37uOqGHDDzuAI=";
      })
      (pkgs.fetchurl {
        url = "https://www.powershellgallery.com/api/v2/package/Microsoft.Graph.Users/${version}";
        hash = "sha256-S1XGvB8rt4erhXClD3lbilzJ9Oxgr2S+gCXb0jI3mlk=";
      })
      (pkgs.fetchurl {
        url = "https://www.powershellgallery.com/api/v2/package/Microsoft.Graph.Calendar/${version}";
        hash = "sha256-spiUkpnZAOjGYpqGQPZOfmPNR1Q3eo1eQRQvuCFjgCA=";
      })
    ];
    nativeBuildInputs = [ pkgs.unzip ];
    dontUnpack = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall
      mkdir -p "$out/share/powershell/Modules"
      for src in $srcs; do
        dir=$(mktemp -d)
        unzip -q "$src" -d "$dir"
        manifest=$(find "$dir" -maxdepth 1 -name '*.psd1' -print -quit)
        cp -r "$dir" "$out/share/powershell/Modules/$(basename "$manifest" .psd1)"
        rm -rf "$dir"
      done
      runHook postInstall
    '';
  };

  graphModules = [
    "Microsoft.Graph.Authentication"
    "Microsoft.Graph.Users"
    "Microsoft.Graph.Calendar"
  ];
  modulePath = "${cfg.package}/share/powershell/Modules";

  pwsh = pkgs.powershell.overrideAttrs (old: {
    pname = "powershell-with-msgraph";
    postInstall = (old.postInstall or "") + ''
      # Use PowerShell's native module discovery and leave PSModulePath untouched.
      for module in ${lib.escapeShellArgs graphModules}; do
        ln -sT "${modulePath}/$module" "$out/share/powershell/Modules/$module"
        printf 'Import-Module "%s/Modules/%s" -Global -ErrorAction Stop\n' "$out/share/powershell" "$module"
      done > "$out/bin/Import-NixMicrosoftGraph.ps1"
    '';
  });
in
{
  options.modules.development.msgraph = {
    enable = lib.mkEnableOption "Microsoft Graph PowerShell SDK";

    package = lib.mkOption {
      type = lib.types.package;
      default = moduleSet;
      defaultText = lib.literalExpression "built-in module set";
      description = "Package providing the Microsoft Graph modules under share/powershell/Modules.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ pwsh ];
  };
}
