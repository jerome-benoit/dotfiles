{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.modules.development.cb365;
  stdenv = pkgs.stdenvNoCC;
  hp = stdenv.hostPlatform;
  pins =
    (import ./pins {
      inherit lib;
      inherit (pkgs) fetchurl fetchzip;
    }).cb365;

  platformKey =
    {
      aarch64-darwin = "darwin_arm64";
      aarch64-linux = "linux_arm64";
      x86_64-linux = "linux_amd64";
    }
    .${hp.system} or null;

  cb365Package =
    if platformKey != null && pins.sources ? ${platformKey} then
      stdenv.mkDerivation {
        pname = "cb365";
        inherit (pins) version;
        src = pins.sources.${platformKey};
        sourceRoot = ".";
        installPhase = ''
          runHook preInstall
          install -Dm755 cb365 -t $out/bin
          runHook postInstall
        '';
        meta = with lib; {
          description = "Scriptable Microsoft 365 CLI (mail, calendar, tasks, Teams)";
          homepage = "https://github.com/nz365guy/cb365";
          license = licenses.mit;
          mainProgram = "cb365";
        };
      }
    else
      null;

  optionalPackages = config.modules.core.lib.mkOptionalPackages [
    {
      package = cfg.package;
      warning = "cb365: package not available for system ${hp.system}";
    }
  ];
in
{
  options.modules.development.cb365 = {
    enable = lib.mkEnableOption "cb365 Microsoft 365 CLI";

    package = config.modules.core.lib.mkOptionalPackageOption {
      default = cb365Package;
      defaultText = lib.literalExpression "cb365Package";
      description = "cb365 CLI package";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = optionalPackages.packages;
    warnings = optionalPackages.warnings;
  };
}
