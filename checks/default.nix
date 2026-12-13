{
  self,
  pkgs,
  nixpkgs,
  home-manager,
  sops-nix,
}:
let
  development = import ./development.nix {
    inherit home-manager pkgs;
    inputs = self.inputs;
  };
in
{
  aoe-plugins = import ./aoe-plugins.nix {
    inherit pkgs home-manager;
    inputs = self.inputs;
  };
  caveman = import ./caveman.nix {
    inherit pkgs;
    package = self.packages.${pkgs.stdenv.hostPlatform.system}.caveman;
  };
  ci-contract = import ./ci-contract.nix {
    inherit
      home-manager
      nixpkgs
      self
      pkgs
      ;
  };
  inherit development;
  consumers = import ./consumers.nix {
    inherit pkgs home-manager;
    inputs = self.inputs;
  };
  opencode-desktop = development.tests.opencode-desktop;
  email = import ./email.nix {
    inherit
      self
      home-manager
      pkgs
      sops-nix
      ;
  };
  gpu = import ./gpu.nix {
    inherit pkgs nixpkgs home-manager;
    inputs = self.inputs;
  };
  hai-proxy-ghostty = import ./hai-proxy-ghostty.nix { inherit pkgs; };
  hermes-agent = import ./hermes-agent.nix {
    inherit pkgs home-manager;
    inputs = self.inputs;
  };
  secrets = import ./secrets.nix { inherit pkgs; };
  formatting = (import ./formatting.nix { inherit self pkgs; }).check;
  symlinks = import ./symlinks.nix { inherit self pkgs; };
  statix = import ./statix.nix { inherit self pkgs; };
  deadnix = import ./deadnix.nix { inherit self pkgs; };
}
