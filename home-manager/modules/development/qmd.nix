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
          # Workaround: batch and choice reranking reuse scores from different candidate sets.
          # Remove when upstream preserves ordered candidates on warm batch and choice calls.
          ../../../patches/qmd-rerank-candidate-cache.patch
          # Workaround: Decisions endpoints shadow GGUF URLs and embedding models during pull.
          # Remove when upstream preserves GGUF downloads and routes pulls by model role.
          ../../../patches/qmd-model-routing.patch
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
