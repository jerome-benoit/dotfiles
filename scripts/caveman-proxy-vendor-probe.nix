{
  flake ? builtins.getFlake ("git+file://" + builtins.getEnv "NIX_HASH_FIX_ROOT"),
  system ? builtins.currentSystem,
}:
(flake.packages.${system}.caveman.runtime.proxy.overrideAttrs {
  name = "caveman-proxy-vendor";
  vendorHash = flake.inputs.nixpkgs.lib.fakeHash;
}).goModules
