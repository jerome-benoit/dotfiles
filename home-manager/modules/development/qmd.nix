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
          # Workaround: Decisions routing intercepts downloads, and HTTP models share cache filenames.
          # Remove when upstream routes by role, isolates and atomically refreshes downloads, and redacts signed URLs.
          ../../../patches/qmd-model-routing.patch
        ];
        # Workaround: ipull can pad short bodies, misplace HTTP bytes, or cap transfer progress.
        # Remove when ipull validates lengths and ranges, safely retries non-range transfers, and QMD uses uncapped progress.
        buildPhase = previousAttrs.buildPhase + ''
          patch --directory=node_modules/ipull --strip=1 --fuzz=0 < ${../../../patches/qmd-ipull-http-length.patch}
        '';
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
