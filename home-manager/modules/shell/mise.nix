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
        # Workaround: route Sigstore TUF through mise's rustls client on Darwin.
        if isDarwin then
          mise.overrideAttrs (previousAttrs: {
            patches = (previousAttrs.patches or [ ]) ++ [
              ../../../patches/mise-darwin-tls13.patch
            ];
          })
        else
          mise;
      enableZshIntegration = false;
    };
  };
}
