{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.modules.development.qmd;
  system = pkgs.stdenv.hostPlatform.system;

  upstreamQmd = inputs.qmd.packages.${system}.default or null;
  qmdPackage =
    if upstreamQmd == null then
      null
    else
      upstreamQmd.overrideAttrs (previousAttrs: {
        patches = (previousAttrs.patches or [ ]) ++ [
          # Workaround: Decisions endpoints shadow direct HTTP(S) GGUF rerank URLs.
          # Remove when upstream preserves direct GGUF downloads alongside Decisions.
          ../../../patches/qmd-https-gguf-rerank.patch
        ];
      });

  optionalPackages = config.modules.core.lib.mkOptionalPackages [
    {
      package = cfg.package;
      warning = "qmd: package not available for system ${system}";
    }
  ];
in
{
  options.modules.development.qmd = {
    enable = lib.mkEnableOption "QMD configuration";

    package = config.modules.core.lib.mkOptionalPackageOption {
      default = qmdPackage;
      defaultText = lib.literalExpression "inputs.qmd.packages.\${system}.default";
      description = "QMD CLI package";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = optionalPackages.packages;
    warnings = optionalPackages.warnings;
  };
}
