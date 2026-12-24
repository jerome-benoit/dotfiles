{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.modules.shell.mise;
  mkPlatformPackage = config.modules.core.lib.mkPlatformPackage;
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
in
{
  options.modules.shell.mise = {
    enable = lib.mkEnableOption "mise configuration";
  };

  config = lib.mkIf cfg.enable {
    programs.mise = {
      enable = true;
      package =
        let
          mise = mkPlatformPackage "mise" { nixOn = "all"; };
        in
        if isDarwin then
          mise.overrideAttrs (previousAttrs: {
            patches = (previousAttrs.patches or [ ]) ++ [
              # Workaround: Sigstore TUF defaults to Secure Transport, which lacks TLS 1.3.
              ../../../patches/mise-darwin-tls13.patch
            ];
            # The backported regressions live outside mise and mise-util.
            cargoTestFlags = previousAttrs.cargoTestFlags ++ [
              "--package=mise-sigstore"
              "--package=mise-tls"
            ];
          })
        else
          mise;
      enableZshIntegration = false;
    };
  };
}
