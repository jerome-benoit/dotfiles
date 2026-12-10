{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.modules.development.haiProxy;
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
  launcher = pkgs.writeShellScriptBin "hai-proxy-ghostty" ''
    exec ${pkgs.python3}/bin/python3 ${./hai-proxy-ghostty.py} ${./hai-proxy-ghostty.applescript}
  '';
in
{
  options.modules.development.haiProxy = {
    enable = lib.mkEnableOption "HAI proxy in a dedicated Ghostty tab on Darwin";
    enableService = lib.mkEnableOption "HAI Proxy tab at GUI login";
  };

  config = lib.mkIf (cfg.enable && isDarwin) {
    assertions = [
      {
        assertion = config.modules.programs.ghostty.enable;
        message = "haiProxy requires modules.programs.ghostty.enable.";
      }
    ];
    home.packages = [ launcher ];
    launchd.agents.hai-proxy-ghostty = lib.mkIf cfg.enableService {
      enable = true;
      config = {
        ProgramArguments = [ "${launcher}/bin/hai-proxy-ghostty" ];
        LimitLoadToSessionType = "Aqua";
        RunAtLoad = true;
        # One-shot: reopening Ghostty must not create another tab or retry failed HAI startup.
        KeepAlive = false;
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/hai-proxy-ghostty.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/hai-proxy-ghostty.log";
      };
    };
  };
}
