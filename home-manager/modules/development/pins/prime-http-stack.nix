let
  names = [
    "httpcore2"
    "httpx2"
  ];
  # Accept plain X.Y.Z releases at or above the fix for GHSA-7px4-cqxm-cg2p.
  validVersion =
    version:
    builtins.match "[0-9]+\\.[0-9]+\\.[0-9]+" version != null
    && builtins.compareVersions version "2.18.4" >= 0;
  keepPinned =
    packages:
    if
      builtins.any (package: builtins.elem package.name names && !validVersion package.version) packages
    then
      names
    else
      [ ];
in
{
  inherit names validVersion keepPinned;
}
