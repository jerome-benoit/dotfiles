{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.modules.development.haiProxy;
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
  applications =
    if config.targets.darwin.copyApps.enable then
      "${config.home.homeDirectory}/${config.targets.darwin.copyApps.directory}"
    else if config.targets.darwin.linkApps.enable then
      "${config.home.homeDirectory}/${config.targets.darwin.linkApps.directory}"
    else if config.programs.ghostty.package != null then
      "${config.programs.ghostty.package}/Applications"
    else
      "";
  launcher = pkgs.writeShellScriptBin "hai-proxy-ghostty" ''
    exec ${pkgs.python3}/bin/python3 ${./hai-proxy-ghostty.py} ${./hai-proxy-ghostty.applescript} ${lib.escapeShellArg applications}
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
