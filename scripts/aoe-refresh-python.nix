{
  pkgs ?
    let
      flake = builtins.getFlake ("git+file://" + toString ../.);
    in
    import flake.inputs.nixpkgs { system = builtins.currentSystem; },
}:
pkgs.python3.withPackages (ps: [ ps.packaging ])
