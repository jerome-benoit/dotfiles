{
  description = "Fraggle's nix flakes configuration";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixpkgs-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    opencode = {
      url = "github:anomalyco/opencode";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    opencode-nvim = {
      url = "github:NickvanDyke/opencode.nvim";
      flake = false;
    };
    agent-of-empires = {
      url = "github:agent-of-empires/agent-of-empires";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        flake-parts.follows = "flake-parts";
      };
    };
    caveman = {
      url = "github:JuliusBrussee/caveman/main";
      flake = false;
    };
    openspec = {
      url = "github:Fission-AI/OpenSpec";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    pi = {
      url = "github:earendil-works/pi/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    qmd = {
      url = "github:tobi/qmd";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        flake-utils.follows = "flake-utils";
      };
    };
    colibri = {
      url = "github:JustVugg/colibri";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        flake-utils.follows = "flake-utils";
      };
    };
    flake-utils.url = "github:numtide/flake-utils";
    flake-parts.url = "github:hercules-ci/flake-parts";
    nix-openclaw-tools = {
      url = "github:openclaw/nix-openclaw-tools";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    hermes-agent = {
      url = "github:NousResearch/hermes-agent";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        flake-parts.follows = "flake-parts";
        home-manager.follows = "home-manager";
        pyproject-nix.follows = "pyproject-nix";
        uv2nix.follows = "uv2nix";
        pyproject-build-systems.follows = "pyproject-build-systems";
      };
    };
    hermes-labs-plugins = {
      # Remove the revision pin when upstream protects outstanding references during Copilot lock eviction.
      url = "github:NousResearch/hermes-labs-plugins/39fa2bdb4bbd77d7ed6d2feac9532fbe5ee95761";
      flake = false;
    };
    pyproject-nix = {
      url = "github:pyproject-nix/pyproject.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    uv2nix = {
      url = "github:pyproject-nix/uv2nix";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        pyproject-nix.follows = "pyproject-nix";
      };
    };
    pyproject-build-systems = {
      url = "github:pyproject-nix/build-system-pkgs";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        pyproject-nix.follows = "pyproject-nix";
        uv2nix.follows = "uv2nix";
      };
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      ...
    }@inputs:
    let
      constants = import ./constants.nix;
      privateConfig = import ./secrets/default.nix;
      systems = nixpkgs.lib.mapAttrsToList (_: sys: sys.arch) constants.systems;
      forAllSystems = nixpkgs.lib.genAttrs systems;

      # Workaround: Debian Sources returns 404 for patches required by UnZip.
      # Remove when the pinned Nixpkgs recipe can fetch and apply its patches.
      unzipOverlay = _: prev: {
        unzip = prev.unzip.override {
          fetchDebianPatch =
            {
              pname,
              version,
              debianRevision ? null,
              patch,
              name ? patch,
              hash,
              ...
            }@args:
            if pname == "unzip" && version == "6.0" && debianRevision == "31" then
              # Keep the normalized fixed-output patch paths so downstream substitutes still match.
              prev.fetchpatch {
                inherit name hash;
                url = "https://snapshot.debian.org/archive/debian/20260810T202458Z/pool/main/u/unzip/unzip_6.0-31.debian.tar.xz";
                decode = "tar -xOJ -f - ${prev.lib.escapeShellArg "debian/patches/${patch}"}";
              }
            else
              prev.fetchDebianPatch args;
        };
      };

      # Workaround: nixd 2.9.4 fails to compile against LLVM 23.1.7's
      # ParseCommandLineOptions signature. Backport upstream commit 147dcafcd2.
      # Remove when the pinned Nixpkgs builds nixd with llvmPackages_21.
      nixdOverlay = _: prev: {
        nixd = prev.nixd.override { llvmPackages = prev.llvmPackages_21; };
      };

      # Workaround: FastAPI 0.162 emits native OpenTelemetry spans, breaking the
      # span-count assertions in opentelemetry-instrumentation-fastapi 0.64b0.
      # Backport the disabledTestPaths list from upstream nixpkgs PR #607096.
      # Remove when the pinned Nixpkgs includes that fix or the pair is compatible.
      otelFastapiOverlay = _: prev: {
        python3Packages = prev.python3Packages.overrideScope (
          _self: super: {
            opentelemetry-instrumentation-fastapi =
              super.opentelemetry-instrumentation-fastapi.overrideAttrs
                (old: {
                  disabledTestPaths = (old.disabledTestPaths or [ ]) ++ [
                    "instrumentation/opentelemetry-instrumentation-fastapi/tests/test_fastapi_instrumentation.py::TestFastAPIManualInstrumentation::test_sub_app_fastapi_call"
                    "instrumentation/opentelemetry-instrumentation-fastapi/tests/test_fastapi_instrumentation.py::TestFastAPIManualInstrumentation::test_uninstrument_app"
                    "instrumentation/opentelemetry-instrumentation-fastapi/tests/test_fastapi_instrumentation.py::TestFastAPIManualInstrumentation::test_uninstrument_app_after_instrument"
                    "instrumentation/opentelemetry-instrumentation-fastapi/tests/test_fastapi_instrumentation.py::TestFastAPIFallback::test_no_instrumentation"
                    "instrumentation/opentelemetry-instrumentation-fastapi/tests/test_fastapi_instrumentation.py::TestFastAPIHostHeaderURL::test_sub_app_fastapi_call"
                    "instrumentation/opentelemetry-instrumentation-fastapi/tests/test_fastapi_instrumentation.py::TestFastAPIHostHeaderURLNewSemconv::test_sub_app_fastapi_call"
                    "instrumentation/opentelemetry-instrumentation-fastapi/tests/test_fastapi_instrumentation.py::TestFastAPIHostHeaderURLBothSemconv::test_sub_app_fastapi_call"
                  ];
                });
          }
        );
      };

      # Workaround: podman-py 5.8.0 tests assume lowercase URL escapes in
      # requests-mock history. Backport upstream commit 649e91b8fd46.
      # Remove when the pinned Nixpkgs source or recipe includes this fix.
      podmanOverlay = _: prev: {
        python3Packages = prev.python3Packages.overrideScope (
          _self: super: {
            podman = super.podman.overridePythonAttrs (old: {
              patches = (old.patches or [ ]) ++ [
                (prev.fetchpatch {
                  url = "https://github.com/containers/podman-py/commit/649e91b8fd462d2c1fce54c1d905d3b11c41f7af.patch";
                  hash = "sha256-YC8hOE7z1SX7dqh71DkOk385H274Ws5trEyu6HofFGE=";
                })
              ];
            });
          }
        );
      };

      # Backport Nixpkgs #607300: relax Poetry's findpython bound so it can
      # use the pinned Nixpkgs findpython 0.9.0.
      # Remove when the pinned Nixpkgs includes the fix or Poetry accepts 0.9.0.
      poetryOverlay = _: prev: {
        poetry = prev.poetry.overridePythonAttrs (old: {
          pythonRelaxDeps = old.pythonRelaxDeps ++ [ "findpython" ];
        });
      };

      # Backport Nixpkgs commit 9d661538: Renovate shares Node.js with pnpm,
      # so excluding pnpm's Node.js also excludes a runtime dependency.
      # Remove when the pinned Nixpkgs includes the fix.
      renovateOverlay = _: prev: {
        renovate = prev.renovate.overrideAttrs (old: {
          disallowedRequisites = builtins.filter (
            dep: dep != prev.pnpm_11.nodejs-slim
          ) old.disallowedRequisites;
        });
      };

      baseOverlays = [
        unzipOverlay
        nixdOverlay
        otelFastapiOverlay
        podmanOverlay
        poetryOverlay
        renovateOverlay
      ];

      unzipPkgs = nixpkgs.lib.mapAttrs (_: pkgs: pkgs.appendOverlays baseOverlays) nixpkgs.legacyPackages;

      # Inject the overlay into upstream recipes that read legacyPackages.
      withUnzipPkgs =
        input:
        let
          reconfiguredInputs = input.inputs // {
            nixpkgs = input.inputs.nixpkgs // {
              legacyPackages = unzipPkgs;
            };
          };
          outputs = (import "${input}/flake.nix").outputs (
            reconfiguredInputs
            // {
              self =
                input
                // outputs
                // {
                  inputs = reconfiguredInputs;
                  inherit outputs;
                };
            }
          );
        in
        input // outputs;

      withPackageOverlay =
        input: name:
        input
        // {
          packages = nixpkgs.lib.mapAttrs (
            arch: packages:
            if builtins.elem arch systems then
              let
                pkgs = unzipPkgs.${arch}.appendOverlays [ input.overlays.default ];
              in
              packages
              // {
                default = pkgs.${name};
                ${name} = pkgs.${name};
              }
            else
              packages
          ) input.packages;
        };

      opencodeInput = withUnzipPkgs inputs.opencode;

      packageInputs = inputs // {
        agent-of-empires = withUnzipPkgs inputs.agent-of-empires;
        hermes-agent = withUnzipPkgs inputs.hermes-agent;
        opencode = opencodeInput;
        openspec = withPackageOverlay inputs.openspec "openspec";
        pi = withPackageOverlay inputs.pi "pi";
        qmd = withUnzipPkgs inputs.qmd;
        nix-openclaw-tools = inputs.nix-openclaw-tools // {
          # The upstream flake imports Nixpkgs directly. Reuse its recipes and toolchain.
          packages = nixpkgs.lib.mapAttrs (
            arch: packages:
            let
              pkgs = unzipPkgs.${arch};
              source = inputs.nix-openclaw-tools;
            in
            packages
            // {
              camsnap = pkgs.callPackage "${source}/nix/pkgs/camsnap.nix" { };
              summarize = pkgs.callPackage "${source}/nix/pkgs/summarize.nix" {
                pnpm = pkgs.pnpm_11;
                nodejs = pkgs.nodejs_24;
              };
            }
            // nixpkgs.lib.optionalAttrs (packages ? imsg) {
              imsg = pkgs.callPackage "${source}/nix/pkgs/imsg.nix" { };
            }
          ) inputs.nix-openclaw-tools.packages;
        };
      };

      localOverlays = baseOverlays ++ [
        (
          _: prev:
          nixpkgs.lib.optionalAttrs prev.stdenv.hostPlatform.isDarwin {
            # Workaround: Crush tests hard-code /tmp instead of using the build's temporary directory.
            # Remove when upstream isolates each test workspace under the configured temporary directory.
            crush = prev.crush.overrideAttrs (previousAttrs: {
              postPatch = (previousAttrs.postPatch or "") + ''
                substituteInPlace internal/agent/common_test.go \
                  --replace-fail '"/tmp/crush-test/"' 'os.TempDir()'
              '';
            });
          }
        )
      ];

      mkPkgs =
        arch:
        let
          isDarwin = nixpkgs.legacyPackages.${arch}.stdenv.hostPlatform.isDarwin;
        in
        import nixpkgs {
          system = arch;
          overlays = localOverlays;
          config = {
            allowUnfree = true;
            nvidia.acceptLicense = true;
            # Exception: Darwin Nheko requires insecure olm-3.2.16.
            # Remove when that dependency leaves Nheko's closure or is no longer insecure.
            permittedInsecurePackages = nixpkgs.lib.optionals isDarwin [ "olm-3.2.16" ];
          };
        };

      mkHomeConfiguration =
        {
          arch,
          profile,
          username,
        }:
        home-manager.lib.homeManagerConfiguration {
          pkgs = mkPkgs arch;
          extraSpecialArgs = {
            inputs = packageInputs;
            inherit
              username
              profile
              constants
              privateConfig
              ;
          };
          modules = [
            packageInputs.hermes-agent.homeManagerModules.default
            inputs.sops-nix.homeManagerModules.sops
            ./home-manager/home.nix
          ];
        };
    in
    {
      homeConfigurations = {
        "${privateConfig.identity.username}" = mkHomeConfiguration {
          arch = constants.systems.linux.arch;
          profile = constants.profiles.desktop;
          username = privateConfig.identity.username;
        };
        "almalinux" = mkHomeConfiguration {
          arch = constants.systems.linux.arch;
          profile = constants.profiles.server;
          username = "almalinux";
        };
        "${privateConfig.work.username}" = mkHomeConfiguration {
          arch = constants.systems.darwin.arch;
          profile = constants.profiles.desktop;
          username = privateConfig.work.username;
        };
      };

      packages =
        nixpkgs.lib.genAttrs
          [
            "aarch64-darwin"
            "aarch64-linux"
            "x86_64-linux"
          ]
          (arch: {
            caveman = (mkPkgs arch).callPackage ./home-manager/modules/development/caveman/package.nix {
              src = inputs.caveman;
            };
          });

      formatter = forAllSystems (
        arch:
        let
          pkgs = mkPkgs arch;
        in
        (import ./checks/formatting.nix { inherit self pkgs; }).formatter
      );

      checks = forAllSystems (
        arch:
        let
          pkgs = unzipPkgs.${arch};
          baseChecks = import ./checks {
            inputs = packageInputs;
            inherit
              home-manager
              nixpkgs
              self
              pkgs
              ;
            inherit (inputs) sops-nix;
          };
          homeConfigChecks =
            if arch == "x86_64-linux" then
              {
                "home-${privateConfig.identity.username}" =
                  self.homeConfigurations.${privateConfig.identity.username}.activationPackage;
                home-almalinux = self.homeConfigurations.almalinux.activationPackage;
                prime-agent =
                  self.homeConfigurations.${privateConfig.identity.username}.config.modules.development.primeAgent.package;
              }
            else if arch == "aarch64-darwin" then
              {
                "home-${privateConfig.work.username}" =
                  self.homeConfigurations.${privateConfig.work.username}.activationPackage;
                prime-agent =
                  self.homeConfigurations.${privateConfig.work.username}.config.modules.development.primeAgent.package;
              }
            else
              { };
        in
        baseChecks // homeConfigChecks
      );
    };
}
