{
  lib,
  fetchurl,
  fetchzip,
}:

let
  readPin = file: builtins.fromJSON (builtins.readFile file);
  renderVersion = template: version: builtins.replaceStrings [ "{version}" ] [ version ] template;

  ompData = readPin ./omp.json;
  primeAgentData = readPin ./prime-agent.json;
  cavemanData = readPin ./caveman.json;
  cb365Data = readPin ./cb365.json;

  expectedCb365Keys = [
    "darwin_arm64"
    "linux_amd64"
    "linux_arm64"
  ];
  expectedOmpKeys = [
    "darwin-arm64"
    "linux-arm64"
    "linux-x64"
  ];
  expectedPrimePythonKeys = [
    "httpcore2"
    "httpx2"
    "mcp"
    "mcp-types"
    "opentelemetry-api"
  ];
in
assert builtins.attrNames ompData.hashes == expectedOmpKeys;
assert builtins.attrNames primeAgentData.python == expectedPrimePythonKeys;
assert builtins.attrNames cb365Data.hashes == expectedCb365Keys;
assert
  primeAgentData.rlmExtraPackages == lib.sort builtins.lessThan primeAgentData.rlmExtraPackages;
{
  caveman = {
    inherit (cavemanData) pnpmDepsHash proxyVendorHash;
    runtimeVersion = cavemanData.runtime.version;
    blocks = {
      inherit (cavemanData.blocks) version vendorHash;
      src = fetchzip {
        url = renderVersion cavemanData.blocks.src.urlTemplate cavemanData.blocks.version;
        hash = cavemanData.blocks.src.hash;
      };
    };
    licenses = lib.mapAttrs (
      name: hash:
      fetchurl {
        url =
          builtins.replaceStrings [ "{version}" "{name}" ] [ cavemanData.runtime.version name ]
            cavemanData.licenses.urlTemplate;
        inherit hash;
      }
    ) cavemanData.licenses.hashes;
    runtime = lib.mapAttrs (
      platform: binaries:
      lib.mapAttrs (
        name: hash:
        fetchurl {
          url =
            builtins.replaceStrings
              [ "{version}" "{name}" "{platform}" ]
              [ cavemanData.runtime.version name platform ]
              cavemanData.runtime.urlTemplate;
          inherit hash;
        }
      ) binaries
    ) cavemanData.runtime.hashes;
  };

  cb365 = {
    inherit (cb365Data) version;
    sources = lib.mapAttrs (
      platform: hash:
      fetchurl {
        url =
          builtins.replaceStrings [ "{version}" "{platform}" ] [ cb365Data.version platform ]
            cb365Data.urlTemplate;
        inherit hash;
      }
    ) cb365Data.hashes;
  };

  omp = {
    inherit (ompData) version;
    sources = lib.mapAttrs (
      key: hash:
      fetchurl {
        url = builtins.replaceStrings [ "{version}" "{key}" ] [ ompData.version key ] ompData.urlTemplate;
        inherit hash;
      }
    ) ompData.hashes;
  };

  primeAgent = {
    inherit (primeAgentData)
      version
      cargoHash
      rlmExtraPackages
      snapshotRequirement
      ;
    src = fetchzip {
      url = renderVersion primeAgentData.src.urlTemplate primeAgentData.version;
      hash = primeAgentData.src.hash;
      stripRoot = false;
    };
    python = lib.mapAttrs (
      _key: dependency:
      dependency
      // {
        src = fetchurl {
          inherit (dependency) url hash;
        };
      }
    ) primeAgentData.python;
  };
}
