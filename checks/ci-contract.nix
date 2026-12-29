{
  self,
  pkgs,
  nixpkgs,
  home-manager,
}:

let
  lib = pkgs.lib;
  sources = import ../home-manager/modules/development/pins {
    inherit (pkgs) lib;
    fetchurl = arguments: arguments;
    fetchzip = arguments: arguments;
  };
  primeAgentSource = pkgs.fetchzip sources.primeAgent.src;
  primeAgentRuntimeRoot = "${primeAgentSource}/prime-agent-runtime";
  primeAgentRuntimeProject = lib.importTOML "${primeAgentRuntimeRoot}/pyproject.toml";
  primeAgentRuntimeLock = lib.importTOML "${primeAgentRuntimeRoot}/uv.lock";
  primeHttpStack = import ../home-manager/modules/development/pins/prime-http-stack.nix;
  primeAgentRetainedWheels = primeHttpStack.keepPinned primeAgentRuntimeLock.package;
  cavemanSource = self.inputs.caveman;
  cavemanProxy = self.packages.${pkgs.stdenv.hostPlatform.system}.caveman.runtime.proxy;
  proxyVendorProbe = import ../scripts/caveman-proxy-vendor-probe.nix {
    flake = self;
    system = pkgs.stdenv.hostPlatform.system;
  };
  binaryRelease = builtins.match "bin-v([^\n]+)\n?" (
    builtins.readFile "${cavemanSource}/packages/cli/BINARY_RELEASE"
  );
  blocksRelease = builtins.match "v([^ ]+) [0-9a-f]+\n?" (
    builtins.readFile "${cavemanSource}/packages/cli/BLOCKS_RELEASE"
  );
  dummyPythonPackages = lib.genAttrs [
    "beautifulsoup4"
    "httpx"
    "lxml"
    "numpy"
    "pandas"
    "pillow"
    "pydantic"
    "python-dotenv"
    "pyyaml"
    "requests"
    "tomli"
  ] (name: name);
  rlmPackages = import ../home-manager/modules/development/pins/rlm-packages.nix {
    ps = dummyPythonPackages;
    scipy = "scipy";
    tyro = "tyro";
  };

  platformKeys = {
    aarch64-darwin = "darwin-arm64";
    aarch64-linux = "linux-arm64";
    x86_64-linux = "linux-x64";
  };
  consumerSystems = builtins.attrNames platformKeys;
  mkConsumer =
    system: enabledModule:
    home-manager.lib.homeManagerConfiguration {
      pkgs = import nixpkgs { inherit system; };
      modules = [
        ../home-manager/modules/core/lib.nix
        ../home-manager/modules/development/omp.nix
        ../home-manager/modules/development/prime-agent.nix
        {
          home = {
            username = "ci-contract";
            homeDirectory = if system == "aarch64-darwin" then "/Users/ci-contract" else "/home/ci-contract";
            stateVersion = "26.05";
          };
          modules.development.${enabledModule}.enable = true;
        }
      ];
    };
  consumerPackages = lib.genAttrs consumerSystems (
    system:
    let
      ompConfig = (mkConsumer system "omp").config;
      primeAgentConfig = (mkConsumer system "primeAgent").config;
    in
    {
      omp = ompConfig.modules.development.omp.package;
      primeAgent = primeAgentConfig.modules.development.primeAgent.package;
      installed = {
        omp = ompConfig.home.packages;
        primeAgent = primeAgentConfig.home.packages;
      };
    }
  );

  consumerContractValid =
    system:
    let
      packages = consumerPackages.${system};
      ompPackage = packages.omp;
      primeAgentPackage = packages.primeAgent;
      expectedKernelNames = lib.sort builtins.lessThan (
        [
          "rlm"
          sources.primeAgent.snapshotRequirement
        ]
        ++ sources.primeAgent.rlmExtraPackages
      );
      pythonRuntimePackages = primeAgentPackage.pythonRuntimePackages;
      runtimeProject = primeAgentRuntimeProject;
      runtimeLock = primeAgentRuntimeLock;
      dependencyName =
        requirement:
        let
          matched = builtins.match "([A-Za-z0-9_.-]+).*" requirement;
        in
        builtins.elemAt matched 0;
      declaredRuntimeDependencies = lib.sort builtins.lessThan (
        map dependencyName runtimeProject.project.dependencies
      );
      expectedRlm = primeAgentPackage.runtimePackage;
      actualRuntimeDependencies = lib.sort builtins.lessThan (
        map (dependency: dependency.pname) expectedRlm.dependencies
      );
      pythonRuntimePackageValid =
        name:
        let
          actual = pythonRuntimePackages.${name};
          expected = sources.primeAgent.python.${name};
          locked = lib.findFirst (package: package.name == name) null runtimeLock.package;
          lockedWheels =
            if locked == null then
              [ ]
            else
              builtins.filter (wheel: lib.hasSuffix "-py3-none-any.whl" wheel.url) locked.wheels;
          lockedWheel = if builtins.length lockedWheels == 1 then builtins.head lockedWheels else null;
          lockedWheelHash =
            if lockedWheel == null then
              null
            else
              builtins.convertHash {
                hash = lib.removePrefix "sha256:" lockedWheel.hash;
                hashAlgo = "sha256";
                toHashFormat = "sri";
              };
        in
        locked != null
        && lockedWheel != null
        && actual.version == expected.version
        && actual.src.url == expected.src.url
        && actual.src.outputHash == expected.src.hash
        && (
          builtins.elem name primeAgentRetainedWheels
          || (
            actual.version == locked.version
            && actual.src.url == lockedWheel.url
            && actual.src.outputHash == lockedWheelHash
          )
        );
      message = detail: "ci-contract (${system}): ${detail}";
    in
    lib.assertMsg (
      builtins.elem ompPackage packages.installed.omp
      && builtins.elem primeAgentPackage packages.installed.primeAgent
    ) (message "an enabled development module does not install its configured package")
    && lib.assertMsg (ompPackage.version == sources.omp.version) (
      message "omp.nix ignores the pinned version"
    )
    && lib.assertMsg (primeAgentPackage.version == sources.primeAgent.version) (
      message "prime-agent.nix ignores the pinned version"
    )
    &&
      lib.assertMsg
        (
          builtins.attrNames pythonRuntimePackages == builtins.attrNames sources.primeAgent.python
          && builtins.all pythonRuntimePackageValid (builtins.attrNames pythonRuntimePackages)
          && runtimeProject.project.name == "prime-agent-runtime"
          && runtimeProject.project.version == expectedRlm.version
          && declaredRuntimeDependencies == actualRuntimeDependencies
          && builtins.elem pythonRuntimePackages.mcp expectedRlm.dependencies
          && lib.versionAtLeast pythonRuntimePackages.mcp.version "2"
          && lib.versionOlder pythonRuntimePackages.mcp.version "3"
        )
        (message "prime-agent.nix runtime package differs from the release Python lock and local HTTP pins")
    && lib.assertMsg (builtins.attrNames primeAgentPackage.kernelRequirements == expectedKernelNames) (
      message "prime-agent.nix kernel requirements differ from the pinned package set"
    );

  effectiveContract = {
    caveman = {
      inherit (sources.caveman)
        blocks
        pnpmDepsHash
        runtimeVersion
        runtime
        licenses
        ;
      proxyVendorHash = cavemanProxy.goModules.outputHash;
      src = {
        inherit (cavemanSource) rev narHash;
      };
    };
    omp = {
      inherit (sources.omp) version sources;
    };
    primeAgent = {
      inherit (sources.primeAgent)
        version
        src
        cargoHash
        rlmExtraPackages
        snapshotRequirement
        ;
      python = lib.mapAttrs (_key: dependency: {
        inherit (dependency) version src;
      }) sources.primeAgent.python;
    };
  };
  effectiveContractFile = pkgs.writeText "ci-effective-contract.json" (
    builtins.toJSON effectiveContract
  );
  updateTestRlmExtraPackages = [
    "beautifulsoup4"
    "httpx"
    "lxml"
    "numpy"
    "pandas"
    "pillow"
    "pydantic"
    "python-dotenv"
    "pyyaml"
    "requests"
    "scipy"
    "tomli"
    "tyro"
  ];
  updateTestBootstrap = lib.concatMapStringsSep "\n" (
    dependency: ''("${dependency}", "${dependency}", "${dependency}"),''
  ) updateTestRlmExtraPackages;
  updateTestCavemanRuntime = lib.mapAttrs (
    platform:
    lib.mapAttrs (
      name: _source:
      builtins.convertHash {
        hash = builtins.hashString "sha256" "${name}_${platform}";
        hashAlgo = "sha256";
        toHashFormat = "sri";
      }
    )
  ) sources.caveman.runtime;
  updateTestCavemanLicenses = lib.mapAttrs (
    name: _source:
    builtins.convertHash {
      hash = builtins.hashString "sha256" name;
      hashAlgo = "sha256";
      toHashFormat = "sri";
    }
  ) sources.caveman.licenses;
  updateTestCavemanSource = pkgs.linkFarm "caveman-source-fixture" [
    {
      name = "packages/cli/BLOCKS_RELEASE";
      path = pkgs.writeText "BLOCKS_RELEASE" (
        "v9.8.7 " + lib.concatStrings (lib.replicate 64 "a") + "\n"
      );
    }
    {
      name = "packages/cli/BINARY_RELEASE";
      path = pkgs.writeText "BINARY_RELEASE" "bin-v9.9.9\n";
    }
  ];
  updateTestNix = pkgs.writeShellScriptBin "nix" ''
    invocation=" $* "
    storePath=""
    if [ "$#" -eq 5 ] && [ "$1" = store ] && [ "$2" = prefetch-file ] \
      && [ "$3" = --unpack ] && [ "$4" = --json ]; then
      case "$5" in
        "https://github.com/PrimeIntellect-ai/prime-agent/releases/download/v9.9.9/prime-agent-9.9.9-src.tar.gz" | \
          "https://github.com/PrimeIntellect-ai/prime-agent/releases/download/v9.9.10/prime-agent-9.9.10-src.tar.gz")
          set -e
          storePath=$(mktemp -d "$TMPDIR/prime-unpacked.XXXXXX")
          cp -R "$MOCK_PRIME_SOURCE/." "$storePath"
          bootstrap="$storePath/crates/pa-core/src/kernel/bootstrap"
          count=${toString (builtins.length updateTestRlmExtraPackages)}
          if [ -n "''${MOCK_RLM_DRIFT:-}" ]; then
            count=$((count + 1))
          fi
          {
            printf 'pub const DEFAULT_RLM_EXTRA_PACKAGES: [(&str, &str, &str); %s] = [\n' "$count"
            printf '%s\n' ${lib.escapeShellArg updateTestBootstrap}
            if [ -n "''${MOCK_RLM_DRIFT:-}" ]; then
              printf '%s\n' '("unpinned-package", "unpinned_package", "unpinned-package"),'
            fi
            printf '%s\n' '];'
          } > "$bootstrap/mod.rs"
          snapshot=dill
          if [ -n "''${MOCK_SNAPSHOT_DRIFT:-}" ]; then
            snapshot=cloudpickle
          fi
          printf 'pub(super) const STATE_SNAPSHOT_REQUIREMENT: &str = "%s";\n' "$snapshot" \
            > "$bootstrap/venv/version.rs"
          if [ -n "''${MOCK_PRIME_CATALOG_MISSING:-}" ]; then
            rm "$storePath/mcp-services.bundled.json"
          fi
          hash=sha256-PPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPP=
          ;;
        "https://github.com/caveman-ai/blocks/archive/refs/tags/v9.8.7.tar.gz")
          if [ -n "''${MOCK_BLOCKS_SOURCE_MISSING:-}" ]; then
            echo "missing Blocks source" >&2
            exit 1
          fi
          hash=sha256-BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
          ;;
        *)
          echo "unexpected unpacked prefetch URL:$5" >&2
          exit 1
          ;;
      esac
    elif [ "$#" -eq 4 ] && [ "$1" = store ] && [ "$2" = prefetch-file ] \
      && [ "$3" = --json ]; then
      case "$4" in
        "https://github.com/can1357/oh-my-pi/releases/download/v9.9.9/omp-darwin-arm64")
          hash=sha256-DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD=
          ;;
        "https://github.com/can1357/oh-my-pi/releases/download/v9.9.9/omp-linux-arm64")
          hash=sha256-LLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLL=
          ;;
        "https://github.com/can1357/oh-my-pi/releases/download/v9.9.9/omp-linux-x64")
          hash=sha256-XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX=
          ;;
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (
            platform: binaries:
            lib.concatStringsSep "\n" (
              lib.mapAttrsToList (name: hash: ''
                "https://github.com/JuliusBrussee/caveman/releases/download/bin-v9.9.9/${name}_${platform}")
                  if [ -n "''${MOCK_CAVEMAN_MISSING:-}" ]; then
                    echo "missing Caveman release asset" >&2
                    exit 1
                  fi
                  hash=${lib.escapeShellArg hash}
                  ;;
              '') binaries
            )
          ) updateTestCavemanRuntime
        )}
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (name: hash: ''
            "https://github.com/JuliusBrussee/caveman/releases/download/bin-v9.9.9/${name}")
              if [ -n "''${MOCK_CAVEMAN_LICENSE_MISSING:-}" ]; then
                echo "missing Caveman license asset" >&2
                exit 1
              fi
              hash=${lib.escapeShellArg hash}
              ;;
          '') updateTestCavemanLicenses
        )}
        *)
          echo "unexpected flat prefetch URL:$4" >&2
          exit 1
          ;;
      esac
    elif [ "$#" -eq 5 ] && [ "$1" = build ] && [ "$2" = --impure ] && [ "$3" = --no-link ] \
      && [ "$4" = --file ] && [ "$NIX_HASH_FIX_ROOT" = "$MOCK_FLAKE_ROOT" ] \
      && [ "$5" = "$MOCK_FLAKE_ROOT/scripts/caveman-proxy-vendor-probe.nix" ]; then
      name=caveman-proxy-vendor-go-modules
      if [ -n "''${MOCK_PROXY_VENDOR_WRONG_MISMATCH:-}" ]; then
        name=unrelated-go-modules
      fi
      printf "error: hash mismatch in fixed-output derivation '/nix/store/00000000000000000000000000000000-%s.drv':\n" "$name" >&2
      printf '         specified: sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\n' >&2
      printf '            got:    sha256-VVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV=\n' >&2
      exit 1
    elif [ "$#" -eq 5 ] && [ "$1" = build ] && [ "$2" = --impure ] \
      && [ "$3" = --no-link ] && [ "$4" = --expr ]; then
      if [[ "$5" == *"src = flake.inputs.caveman;"* ]]; then
        if [ "$NIX_HASH_FIX_ROOT" != "$MOCK_FLAKE_ROOT" ]; then
          echo "unexpected Caveman flake root" >&2
          exit 1
        fi
        name=caveman-pnpm-deps
        if [ -n "''${MOCK_PNPM_VENDOR_WRONG_MISMATCH:-}" ]; then
          name=unrelated-pnpm-deps
        fi
        printf "error: hash mismatch in fixed-output derivation '/nix/store/00000000000000000000000000000000-%s.drv':\n" "$name" >&2
        printf '         specified: sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\n' >&2
        printf '            got:    sha256-NNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNN=\n' >&2
        exit 1
      fi
      if [ -n "''${NIX_HASH_FIX_BLOCKS_URL:-}" ]; then
        if [ "$NIX_HASH_FIX_BLOCKS_URL" != "https://github.com/caveman-ai/blocks/archive/refs/tags/v9.8.7.tar.gz" ] \
          || [ "$NIX_HASH_FIX_BLOCKS_SOURCE_HASH" != sha256-BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB= ]; then
          echo "unexpected Blocks vendoring source" >&2
          exit 1
        fi
        name=caveman-blocks-vendor-go-modules
        if [ -n "''${MOCK_BLOCKS_VENDOR_WRONG_MISMATCH:-}" ]; then
          name=unrelated-go-modules
        fi
        printf "error: hash mismatch in fixed-output derivation '/nix/store/00000000000000000000000000000000-%s.drv':\n" "$name" >&2
        printf '         specified: sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\n' >&2
        printf '            got:    sha256-GGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGG=\n' >&2
        exit 1
      fi
      if [ "$NIX_HASH_FIX_ROOT" != "$MOCK_FLAKE_ROOT" ] \
        || [[ "$NIX_HASH_FIX_SOURCE" != "$TMPDIR"/prime-unpacked.* ]] \
        || [ ! -f "$NIX_HASH_FIX_SOURCE/Cargo.lock" ]; then
        echo "unexpected Cargo vendoring source" >&2
        exit 1
      fi
      if [ -n "''${MOCK_CARGO_WRONG_MISMATCH:-}" ]; then
        cat >&2 <<'EOF'
    error: hash mismatch in fixed-output derivation '/nix/store/00000000000000000000000000000000-other-vendor-staging.drv':
             specified: sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
                got:    sha256-CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC=
    EOF
        exit 1
      fi
      cat >&2 <<'EOF'
    error: hash mismatch in fixed-output derivation '/nix/store/00000000000000000000000000000000-prime-agent-vendor-staging.drv':
             specified: sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
                got:    sha256-CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC=
    EOF
      exit 1
    elif [ "$#" -eq 6 ] && [ "$1" = eval ] && [ "$2" = --impure ] \
      && [ "$3" = --raw ] && [ "$4" = --no-update-lock-file ] && [ "$5" = --expr ]; then
      if [ "$NIX_HASH_FIX_ROOT" != "$MOCK_FLAKE_ROOT" ] \
        || [[ "$6" != *".inputs.caveman.outPath"* ]]; then
        echo "unexpected locked Caveman source lookup" >&2
        exit 1
      fi
      jq -e '.nodes[.nodes[.root].inputs.caveman].locked.rev
        == "1111111111111111111111111111111111111111"' "$MOCK_FLAKE_ROOT/flake.lock" >/dev/null \
        || exit 1
      if [ -n "''${MOCK_CAVEMAN_SOURCE_MISSING:-}" ]; then
        echo "missing locked Caveman source" >&2
        exit 1
      fi
      printf '%s\n' ${updateTestCavemanSource}
      exit
    elif [ "$#" -eq 5 ] && [ "$1" = eval ] && [ "$2" = --impure ] && [ "$3" = --json ] && [ "$4" = --expr ]; then
      exec ${pkgs.nix}/bin/nix --extra-experimental-features nix-command "$@"
    elif [ "$#" -eq 15 ] && [ "$1" = shell ] && [ "$2" = --impure ] && [ "$3" = --file ] \
      && [ "$4" = "$MOCK_FLAKE_ROOT/scripts/aoe-refresh-python.nix" ] \
      && [ "$5" = --command ] && [ "$6" = python3 ]; then
      shift 5
      exec "$@"
    elif [ "$#" -eq 7 ] && [ "$1" = hash ] && [ "$2" = convert ] \
      && [ "$3" = --hash-algo ] && [ "$4" = sha256 ] \
      && [ "$5" = --to ] && [ "$6" = sri ]; then
      case "$7" in
        $(printf 'a%.0s' {1..64})) hash=sha256-1111111111111111111111111111111111111111111= ;;
        $(printf 'b%.0s' {1..64})) hash=sha256-2222222222222222222222222222222222222222222= ;;
        $(printf 'c%.0s' {1..64})) hash=sha256-3333333333333333333333333333333333333333333= ;;
        $(printf 'd%.0s' {1..64})) hash=sha256-4444444444444444444444444444444444444444444= ;;
        $(printf 'e%.0s' {1..64})) hash=sha256-5555555555555555555555555555555555555555555= ;;
        $(printf 'f%.0s' {1..64})) hash=sha256-6666666666666666666666666666666666666666666= ;;
        *)
          echo "unexpected hash conversion:$7" >&2
          exit 1
          ;;
      esac
      printf '%s\n' "$hash"
      exit
    else
      echo "unexpected nix invocation:$invocation" >&2
      exit 1
    fi
    printf '{"hash":"%s","storePath":"%s"}\n' "$hash" "$storePath"
  '';
  updateTestPython = pkgs.writeShellScriptBin "python3" ''
    set -euo pipefail

    [ "$1" = -B ]
    shift
    if [ "$#" -ne 8 ] || [ "$1" != "$MOCK_FLAKE_ROOT/scripts/refresh-aoe-plugins.py" ] \
      || [ "$2" != --update ] || [ "$3" != --previous-aoe-rev ] || [ "$4" != "$MOCK_AOE_PREVIOUS_REV" ] \
      || [ "$5" != --aoe-rev ] || [ "$6" != "$MOCK_AOE_REV" ] || [ "$7" != --pins ] \
      || [[ "$8" != "$TMPDIR/"*/aoe-plugins.json ]] || [ ! -f "$8" ]; then
      echo "unexpected AoE refresher invocation: $*" >&2
      exit 1
    fi

    jq '.plugins["agent-of-empires.cron"].version = "9.9.9"' "$8" > "$8.new"
    mv "$8.new" "$8"
    if [ -n "''${MOCK_AOE_FAILURE:-}" ]; then
      echo "synthetic AoE refresher failure" >&2
      exit 1
    fi
  '';
in
assert
  consumerSystems == [
    "aarch64-darwin"
    "aarch64-linux"
    "x86_64-linux"
  ];
assert
  lib.sort builtins.lessThan (builtins.attrValues platformKeys)
  == builtins.attrNames sources.omp.sources;
assert builtins.attrNames rlmPackages == sources.primeAgent.rlmExtraPackages;
assert builtins.all consumerContractValid consumerSystems;
assert blocksRelease != null && sources.caveman.blocks.version == builtins.head blocksRelease;
assert binaryRelease != null && sources.caveman.runtimeVersion == builtins.head binaryRelease;
assert proxyVendorProbe.name == "caveman-proxy-vendor-go-modules";
assert proxyVendorProbe.outputHash == lib.fakeHash;
assert proxyVendorProbe.outputHashMode == "recursive";
assert proxyVendorProbe.src == cavemanProxy.goModules.src;
assert proxyVendorProbe.patches == cavemanProxy.goModules.patches;
pkgs.runCommandLocal "check-ci-contract"
  {
    nativeBuildInputs = [
      pkgs.actionlint
      pkgs.bash
      pkgs.git
      pkgs.jq
      (import ../scripts/aoe-refresh-python.nix { inherit pkgs; })
      pkgs.renovate
      pkgs.yq-go
    ];
  }
  ''
    export HOME="$TMPDIR/home"
    export XDG_CACHE_HOME="$TMPDIR/cache"
    mkdir -p "$HOME" "$XDG_CACHE_HOME"
    bash ${self}/scripts/fix-nix-hashes.sh validate ${self} ${effectiveContractFile}
    python3 -B ${self}/checks/aoe-pin-refresh.py
    python3 -B ${self}/checks/aoe-plugin-dependencies.py

    fixture="$TMPDIR/update-fixture"
    remote="$TMPDIR/update-remote.git"
    cp -R ${self} "$fixture"
    chmod -R u+w "$fixture"
    rm -rf "$fixture/.git"
    cd "$fixture"
    jq '.root as $root | .nodes["fixture-root"] = .nodes[$root] | del(.nodes[$root])
      | .root = "fixture-root"
      | .nodes[.root].inputs.caveman as $input
      | .nodes["fixture-caveman"] = .nodes[$input] | del(.nodes[$input])
      | .nodes[.root].inputs.caveman = "fixture-caveman"' flake.lock > "$TMPDIR/flake.lock"
    mv "$TMPDIR/flake.lock" flake.lock
    git init --quiet --initial-branch=renovate/ci-contract
    git config user.name "ci-contract"
    git config user.email "ci-contract@example.invalid"
    git add .
    git commit --quiet -m baseline
    base=$(git rev-parse HEAD)
    git init --quiet --bare --initial-branch=main "$remote"
    git remote add origin "$remote"
    git push --quiet -u origin HEAD

    remote_head() {
      git --git-dir="$remote" rev-parse refs/heads/renovate/ci-contract
    }

    assert_remote_head() {
      local localHead remoteHead
      localHead=$(git rev-parse HEAD)
      remoteHead=$(remote_head)
      if [ "$remoteHead" != "$localHead" ]; then
        echo "fixture push did not publish HEAD: local=$localHead remote=$remoteHead" >&2
        return 1
      fi
    }

    assert_remote_unchanged() {
      local expected=$1 actual
      actual=$(remote_head)
      if [ "$actual" != "$expected" ]; then
        echo "updater pushed unexpectedly: expected=$expected actual=$actual" >&2
        return 1
      fi
    }

    assert_tracked_clean() {
      if ! git diff --quiet; then
        echo "updater left unstaged changes" >&2
        git diff --stat >&2
        return 1
      fi
      if ! git diff --cached --quiet; then
        echo "updater left staged changes" >&2
        git diff --cached --stat >&2
        return 1
      fi
    }

    push_fixture_head() {
      git push --quiet origin HEAD
      assert_remote_head
    }

    before=$(git rev-parse HEAD)
    if bash ${self}/scripts/fix-nix-hashes.sh update refs/heads/ci-contract-missing \
      > "$TMPDIR/base-ref.log" 2>&1; then
      echo "update accepted a missing base ref" >&2
      exit 1
    fi
    grep -Fq "ERROR: base ref does not resolve to a commit:" "$TMPDIR/base-ref.log"
    test "$(git rev-parse HEAD)" = "$before"
    assert_tracked_clean
    assert_remote_head

    ompPin=home-manager/modules/development/pins/omp.json
    primePin=home-manager/modules/development/pins/prime-agent.json
    cavemanPin=home-manager/modules/development/pins/caveman.json
    aoePin=home-manager/modules/development/pins/aoe-plugins.json
    primeFixture="$TMPDIR/prime-source"
    mkdir -p "$primeFixture/prime-agent-runtime" "$primeFixture/crates/pa-core/src/kernel/bootstrap/venv"
    printf '%s\n' '[workspace]' 'members = []' > "$primeFixture/Cargo.toml"
    printf '%s\n' 'version = 4' > "$primeFixture/Cargo.lock"
    printf '%s\n' '{}' > "$primeFixture/models.bundled.json"
    printf '%s\n' '{}' > "$primeFixture/mcp-services.bundled.json"
    cat > "$primeFixture/prime-agent-runtime/pyproject.toml" <<'EOF'
    [project]
    name = "prime-agent-runtime"
    version = "0.1.0"
    dependencies = ["mcp>=2,<3", "opentelemetry-api>=1,<2", "pyjwt>=2,<3", "tyro"]
    EOF
    cat > "$primeFixture/prime-agent-runtime/uv.lock" <<EOF
    version = 1

    [[package]]
    name = "httpcore2"
    version = "20.0.1"
    wheels = [{ url = "https://files.pythonhosted.org/mock/httpcore2-20.0.1-py3-none-any.whl", hash = "sha256:$(printf 'a%.0s' {1..64})" }]

    [[package]]
    name = "httpx2"
    version = "20.0.2"
    wheels = [{ url = "https://files.pythonhosted.org/mock/httpx2-20.0.2-py3-none-any.whl", hash = "sha256:$(printf 'b%.0s' {1..64})" }]

    [[package]]
    name = "mcp"
    version = "20.0.3"
    wheels = [{ url = "https://files.pythonhosted.org/mock/mcp-20.0.3-py3-none-any.whl", hash = "sha256:$(printf 'c%.0s' {1..64})" }]

    [[package]]
    name = "mcp-types"
    version = "20.0.4"
    wheels = [{ url = "https://files.pythonhosted.org/mock/mcp_types-20.0.4-py3-none-any.whl", hash = "sha256:$(printf 'd%.0s' {1..64})" }]

    [[package]]
    name = "opentelemetry-api"
    version = "20.0.5"
    wheels = [{ url = "https://files.pythonhosted.org/mock/opentelemetry_api-20.0.5-py3-none-any.whl", hash = "sha256:$(printf 'e%.0s' {1..64})" }]
    EOF
    export MOCK_PRIME_SOURCE="$primeFixture"
    export PATH="${updateTestNix}/bin:${updateTestPython}/bin:$PATH"
    export MOCK_FLAKE_ROOT="$fixture"

    git switch --quiet -c main "$base"
    jq '.version = "9.9.10"' "$primePin" > "$TMPDIR/base-prime.json"
    mv "$TMPDIR/base-prime.json" "$primePin"
    git add "$primePin"
    git commit --quiet -m "main: advance Prime Agent independently"
    git push --quiet origin HEAD:main
    git switch --quiet renovate/ci-contract
    cp "$primePin" "$TMPDIR/branch-prime.json"
    cp "$cavemanPin" "$TMPDIR/branch-caveman.json"

    jq '.version = "9.9.9"' "$ompPin" > "$TMPDIR/pin.json"
    mv "$TMPDIR/pin.json" "$ompPin"
    git add "$ompPin"
    git commit --quiet -m "renovate: bump OMP"
    remoteBefore=$(remote_head)
    bash ${self}/scripts/fix-nix-hashes.sh update origin/main
    assert_remote_unchanged "$remoteBefore"
    push_fixture_head
    test "$(git rev-list --count "$base"..HEAD)" -eq 2
    cmp "$TMPDIR/branch-prime.json" "$primePin"
    cmp "$TMPDIR/branch-caveman.json" "$cavemanPin"
    jq -e '
      .version == "9.9.9"
      and .hashes["darwin-arm64"] == "sha256-DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD="
      and .hashes["linux-arm64"] == "sha256-LLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLL="
      and .hashes["linux-x64"] == "sha256-XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX="
    ' "$ompPin" >/dev/null
    cp "$ompPin" "$TMPDIR/updated-omp.json"

    base=$(git rev-parse HEAD)
    jq '.version = "9.9.9"' "$primePin" > "$TMPDIR/pin.json"
    mv "$TMPDIR/pin.json" "$primePin"
    git add "$primePin"
    git commit --quiet -m "renovate: bump Prime Agent"
    remoteBefore=$(remote_head)
    bash ${self}/scripts/fix-nix-hashes.sh update "$base"
    assert_remote_unchanged "$remoteBefore"
    push_fixture_head
    test "$(git rev-list --count "$base"..HEAD)" -eq 2
    cmp "$TMPDIR/updated-omp.json" "$ompPin"
    cmp "$TMPDIR/branch-caveman.json" "$cavemanPin"
    jq -e '
      .python.httpcore2.version == "20.0.1"
      and .python.httpx2.version == "20.0.2"
      and .python.mcp.version == "20.0.3"
      and .python["mcp-types"].version == "20.0.4"
      and .python["opentelemetry-api"].version == "20.0.5"
    ' "$primePin" >/dev/null
    before=$(git rev-parse HEAD)
    remoteBefore=$(remote_head)
    if MOCK_CARGO_WRONG_MISMATCH=1 bash ${self}/scripts/fix-nix-hashes.sh update "$base" \
      > "$TMPDIR/cargo-error.log" 2>&1; then
      echo "update accepted an unrelated dependency hash mismatch" >&2
      exit 1
    fi
    grep -Fq "cannot determine Prime Agent Cargo hash" "$TMPDIR/cargo-error.log"
    test "$(git rev-parse HEAD)" = "$before"
    assert_tracked_clean
    assert_remote_unchanged "$remoteBefore"

    if MOCK_PRIME_CATALOG_MISSING=1 bash ${self}/scripts/fix-nix-hashes.sh update "$base" \
      > "$TMPDIR/catalog-error.log" 2>&1; then
      echo "update accepted a Prime Agent archive without bundled catalogs" >&2
      exit 1
    fi
    grep -Fq "Prime Agent 9.9.9 release archive is missing bundled catalogs" "$TMPDIR/catalog-error.log"
    test "$(git rev-parse HEAD)" = "$before"
    assert_tracked_clean
    assert_remote_unchanged "$remoteBefore"

    cp "$primePin" "$TMPDIR/updated-prime.json"
    unrelatedBase=$(git rev-parse HEAD)
    jq '.root as $root | .nodes["replacement-root"] = .nodes[$root] | del(.nodes[$root])
      | .root = "replacement-root"
      | .nodes[.root].inputs["agent-of-empires"] as $input
      | .nodes["fixture-aoe"] = .nodes[$input] | del(.nodes[$input])
      | .nodes[.root].inputs["agent-of-empires"] = "fixture-aoe"
      | .nodes[.nodes[.root].inputs.nixpkgs].locked.rev
        = "2222222222222222222222222222222222222222"' flake.lock > "$TMPDIR/flake.lock"
    mv "$TMPDIR/flake.lock" flake.lock
    git add flake.lock
    git commit --quiet -m "renovate: update unrelated flake input"
    before=$(git rev-parse HEAD)
    remoteBefore=$(remote_head)
    bash ${self}/scripts/fix-nix-hashes.sh update "$unrelatedBase"
    test "$(git rev-parse HEAD)" = "$before"
    cmp "$TMPDIR/updated-omp.json" "$ompPin"
    cmp "$TMPDIR/updated-prime.json" "$primePin"
    cmp "$TMPDIR/branch-caveman.json" "$cavemanPin"
    assert_tracked_clean
    assert_remote_unchanged "$remoteBefore"
    cavemanBase=$(git rev-parse HEAD)
    jq '.nodes[.nodes[.root].inputs.caveman].locked.rev
      = "1111111111111111111111111111111111111111"' flake.lock > "$TMPDIR/flake.lock"
    mv "$TMPDIR/flake.lock" flake.lock
    jq '.hashes["linux-x64"] = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="' \
      "$ompPin" > "$TMPDIR/pin.json"
    mv "$TMPDIR/pin.json" "$ompPin"
    git add flake.lock "$ompPin"
    git commit --quiet -m "renovate: update Caveman flake input and OMP"
    cp "$ompPin" "$TMPDIR/pending-omp.json"
    cp "$cavemanPin" "$TMPDIR/pending-caveman.json"
    cp flake.lock "$TMPDIR/pending-flake.lock"
    before=$(git rev-parse HEAD)
    remoteBefore=$(remote_head)
    if MOCK_CAVEMAN_MISSING=1 bash ${self}/scripts/fix-nix-hashes.sh update "$cavemanBase" \
      > "$TMPDIR/caveman-error.log" 2>&1; then
      echo "update accepted a missing Caveman runtime asset" >&2
      exit 1
    fi
    grep -Fq "missing Caveman release asset" "$TMPDIR/caveman-error.log"
    test "$(git rev-parse HEAD)" = "$before"
    cmp "$TMPDIR/pending-caveman.json" "$cavemanPin"
    cmp "$TMPDIR/pending-omp.json" "$ompPin"
    cmp "$TMPDIR/updated-prime.json" "$primePin"
    cmp "$TMPDIR/pending-flake.lock" flake.lock
    assert_tracked_clean
    assert_remote_unchanged "$remoteBefore"
    if MOCK_CAVEMAN_LICENSE_MISSING=1 bash ${self}/scripts/fix-nix-hashes.sh update "$cavemanBase" \
      > "$TMPDIR/caveman-license-error.log" 2>&1; then
      echo "update accepted a missing Caveman license asset" >&2
      exit 1
    fi
    grep -Fq "missing Caveman license asset" "$TMPDIR/caveman-license-error.log"
    test "$(git rev-parse HEAD)" = "$before"
    cmp "$TMPDIR/pending-caveman.json" "$cavemanPin"
    cmp "$TMPDIR/pending-omp.json" "$ompPin"
    cmp "$TMPDIR/updated-prime.json" "$primePin"
    cmp "$TMPDIR/pending-flake.lock" flake.lock
    assert_tracked_clean
    assert_remote_unchanged "$remoteBefore"
    for failure in MOCK_CAVEMAN_SOURCE_MISSING MOCK_BLOCKS_SOURCE_MISSING MOCK_BLOCKS_VENDOR_WRONG_MISMATCH MOCK_PNPM_VENDOR_WRONG_MISMATCH MOCK_PROXY_VENDOR_WRONG_MISMATCH; do
      if env "$failure=1" bash ${self}/scripts/fix-nix-hashes.sh update "$cavemanBase" \
        > "$TMPDIR/blocks-error.log" 2>&1; then
        echo "update accepted invalid locked source or vendor evidence" >&2
        exit 1
      fi
      case "$failure" in
        MOCK_CAVEMAN_SOURCE_MISSING) expected="missing locked Caveman source" ;;
        MOCK_BLOCKS_SOURCE_MISSING) expected="missing Blocks source" ;;
        MOCK_BLOCKS_VENDOR_WRONG_MISMATCH) expected="cannot determine Blocks vendor hash" ;;
        MOCK_PNPM_VENDOR_WRONG_MISMATCH) expected="cannot determine Caveman pnpm hash" ;;
        MOCK_PROXY_VENDOR_WRONG_MISMATCH) expected="cannot determine Caveman proxy vendor hash" ;;
      esac
      grep -Fq "$expected" "$TMPDIR/blocks-error.log"
      test "$(git rev-parse HEAD)" = "$before"
      cmp "$TMPDIR/pending-caveman.json" "$cavemanPin"
      cmp "$TMPDIR/pending-flake.lock" flake.lock
      cmp "$TMPDIR/pending-omp.json" "$ompPin"
      cmp "$TMPDIR/updated-prime.json" "$primePin"
      assert_tracked_clean
      assert_remote_unchanged "$remoteBefore"
    done
    bash ${self}/scripts/fix-nix-hashes.sh update "$cavemanBase"
    assert_remote_unchanged "$remoteBefore"
    push_fixture_head
    test "$(git rev-list --count "$cavemanBase"..HEAD)" -eq 2
    cmp "$TMPDIR/updated-omp.json" "$ompPin"
    cmp "$TMPDIR/updated-prime.json" "$primePin"
    jq -e --argjson runtime ${lib.escapeShellArg (builtins.toJSON updateTestCavemanRuntime)} \
      --argjson licenses ${lib.escapeShellArg (builtins.toJSON updateTestCavemanLicenses)} '
      keys == ["blocks", "licenses", "pnpmDepsHash", "proxyVendorHash", "runtime"]
      and .runtime.version == "9.9.9"
      and .pnpmDepsHash == "sha256-NNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNN="
      and .proxyVendorHash == "sha256-VVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV="
      and .blocks.version == "9.8.7"
      and .blocks.src.hash == "sha256-BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="
      and .blocks.vendorHash == "sha256-GGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGG="
      and .runtime.hashes == $runtime
      and .licenses.hashes == $licenses
    ' "$cavemanPin" >/dev/null
    cmp "$TMPDIR/pending-flake.lock" flake.lock
    assert_tracked_clean

    aoeBase=$(git rev-parse HEAD)
    MOCK_AOE_PREVIOUS_REV=$(jq -er '.nodes[.nodes[.root].inputs["agent-of-empires"]].locked.rev' flake.lock)
    export MOCK_AOE_PREVIOUS_REV
    export MOCK_AOE_REV=3333333333333333333333333333333333333333
    jq --arg rev "$MOCK_AOE_REV" '.nodes[.nodes[.root].inputs["agent-of-empires"]].locked.rev
      = $rev' flake.lock > "$TMPDIR/flake.lock"
    mv "$TMPDIR/flake.lock" flake.lock
    jq '.hashes["linux-x64"] = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="' \
      "$ompPin" > "$TMPDIR/pin.json"
    mv "$TMPDIR/pin.json" "$ompPin"
    git add flake.lock "$ompPin"
    git commit --quiet -m "renovate: update AoE input and OMP"
    before=$(git rev-parse HEAD)
    remoteBefore=$(remote_head)
    if MOCK_AOE_FAILURE=1 bash ${self}/scripts/fix-nix-hashes.sh update "$aoeBase" \
      > "$TMPDIR/aoe-error.log" 2>&1; then
      echo "update accepted AoE refresher failure" >&2
      exit 1
    fi
    grep -Fq "synthetic AoE refresher failure" "$TMPDIR/aoe-error.log"
    test "$(git rev-parse HEAD)" = "$before"
    assert_tracked_clean
    assert_remote_unchanged "$remoteBefore"

    rejectHooks="$TMPDIR/reject-commit"
    mkdir "$rejectHooks"
    cat > "$rejectHooks/pre-commit" <<'EOF'
    #!${pkgs.runtimeShell}
    echo "synthetic commit rejection" >&2
    exit 1
    EOF
    chmod +x "$rejectHooks/pre-commit"
    if GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$rejectHooks" \
      bash ${self}/scripts/fix-nix-hashes.sh update "$aoeBase" > "$TMPDIR/commit-error.log" 2>&1; then
      echo "update ignored commit failure" >&2
      exit 1
    fi
    grep -Fq "synthetic commit rejection" "$TMPDIR/commit-error.log"
    test "$(git rev-parse HEAD)" = "$before"
    assert_tracked_clean
    assert_remote_unchanged "$remoteBefore"

    bash ${self}/scripts/fix-nix-hashes.sh update "$aoeBase"
    test "$(git rev-parse HEAD^)" = "$before"
    expectedPaths=$(printf '%s\n' "$aoePin" "$ompPin" | LC_ALL=C sort)
    actualPaths=$(git diff-tree --no-commit-id --name-only -r HEAD | LC_ALL=C sort)
    test "$actualPaths" = "$expectedPaths"
    jq -e '.plugins["agent-of-empires.cron"].version == "9.9.9"' "$aoePin" >/dev/null
    cmp "$TMPDIR/updated-omp.json" "$ompPin"
    assert_tracked_clean
    assert_remote_unchanged "$remoteBefore"
    before=$(git rev-parse HEAD)
    bash ${self}/scripts/fix-nix-hashes.sh update "$aoeBase"
    test "$(git rev-parse HEAD)" = "$before"
    assert_tracked_clean
    push_fixture_head

    base=$(git rev-parse HEAD)
    jq '.version = "9.9.10"' "$primePin" > "$TMPDIR/prime-agent.json"
    mv "$TMPDIR/prime-agent.json" "$primePin"
    git add "$primePin"
    git commit --quiet -m "renovate: bump Prime Agent with RLM drift"
    push_fixture_head
    remoteBefore=$(remote_head)
    before=$(git rev-parse HEAD)
    if MOCK_RLM_DRIFT=1 bash ${self}/scripts/fix-nix-hashes.sh update "$base" \
      > "$TMPDIR/drift.log" 2>&1; then
      echo "update accepted an unpinned Prime Agent RLM package" >&2
      exit 1
    fi
    grep -Fq "Prime Agent RLM package drift:" "$TMPDIR/drift.log"
    test "$(git rev-parse HEAD)" = "$before"
    assert_tracked_clean
    assert_remote_unchanged "$remoteBefore"
    if MOCK_SNAPSHOT_DRIFT=1 bash ${self}/scripts/fix-nix-hashes.sh update "$base" \
      > "$TMPDIR/snapshot.log" 2>&1; then
      echo "update accepted a changed Prime Agent snapshot requirement" >&2
      exit 1
    fi
    grep -Fq "Prime Agent snapshot requirement drift: upstream=cloudpickle" \
      "$TMPDIR/snapshot.log"
    test "$(git rev-parse HEAD)" = "$before"
    assert_tracked_clean
    assert_remote_unchanged "$remoteBefore"

    # Retain both HTTP wheels when one is stale and the other changes in the lock.
    cp "$primePin" "$TMPDIR/prime-before-stale-lock.json"
    updatedHttpxHash=$(printf 'f%.0s' {1..64})
    sed -e 's/^version = "20\.0\.1"$/version = "2.16.0"/' \
      -e 's/httpcore2-20\.0\.1-py3/httpcore2-2.16.0-py3/' \
      -e 's/^version = "20\.0\.2"$/version = "20.1.2"/' \
      -e 's/httpx2-20\.0\.2-py3/httpx2-20.1.2-py3/' \
      -e "/httpx2-20\.1\.2-py3/s/sha256:[0-9a-f]*/sha256:$updatedHttpxHash/" \
      -e 's/^version = "20\.0\.3"$/version = "20.1.3"/' \
      -e 's/mcp-20\.0\.3-py3/mcp-20.1.3-py3/' \
      "$primeFixture/prime-agent-runtime/uv.lock" > "$TMPDIR/prime-stale-uv.lock"
    mv "$TMPDIR/prime-stale-uv.lock" "$primeFixture/prime-agent-runtime/uv.lock"

    bash ${self}/scripts/fix-nix-hashes.sh update "$base"
    test "$(git rev-parse HEAD^)" = "$before"
    jq -e --slurpfile previous "$TMPDIR/prime-before-stale-lock.json" '
      .python.httpcore2 == $previous[0].python.httpcore2
      and .python.httpx2 == $previous[0].python.httpx2
      and .python.mcp.version == "20.1.3"
    ' "$primePin" >/dev/null
    assert_tracked_clean
    assert_remote_unchanged "$remoteBefore"

    touch "$out"
  ''
