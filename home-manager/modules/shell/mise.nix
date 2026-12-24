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
        # Workaround: Secure Transport stops at TLS 1.2, so attestation and
        # Sigstore TUF fetches fail against servers requiring TLS 1.3.
        # Remove when the selected mise releases 2026.12.14 or newer.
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
