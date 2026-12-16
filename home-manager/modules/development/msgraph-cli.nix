{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.modules.development.msgraphCli;
  system = pkgs.stdenv.hostPlatform.system;

  optionalPackages = config.modules.core.lib.mkOptionalPackages [
    {
      package = cfg.package;
      warning = "msgraph-cli: package not available for system ${system}";
    }
  ];
in
{
  options.modules.development.msgraphCli = {
    enable = lib.mkEnableOption "Microsoft Graph CLI (mgc)";

    package = config.modules.core.lib.mkOptionalPackageOption {
      default = pkgs.msgraph-cli;
      defaultText = lib.literalExpression "pkgs.msgraph-cli";
      description = "Microsoft Graph CLI package";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = optionalPackages.packages;
    warnings = optionalPackages.warnings;
  };
}
