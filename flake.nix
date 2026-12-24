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

      unzipPkgs = nixpkgs.lib.mapAttrs (
        _: pkgs: pkgs.appendOverlays [ unzipOverlay ]
      ) nixpkgs.legacyPackages;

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

      opencodeInput =
        let
          input = withUnzipPkgs inputs.opencode;
          # Workaround: this pin removes htmlparser2 but retains the old node_modules hashes.
          # Remove when the selected source's hash table matches its frozen Bun install.
          nodeModulesHashes =
            nixpkgs.lib.optionalAttrs ((input.rev or null) == "1df3dca34ca83a4894fb6c1bf90c84ebbb2cf3ac")
              {
                x86_64-linux = "sha256-u0NodUxGoQkOKMe+t7CG75X/5EN0oYXjVJGAMWkS9w4=";
                aarch64-darwin = "sha256-3mdGatmm5RSkOw8WVxxfSQRE1HXqefOEXBHPnvMHMlk=";
              };
        in
        input
        // {
          packages = nixpkgs.lib.mapAttrs (
            arch: packages:
            if nodeModulesHashes ? ${arch} then
              let
                cli = packages.default.override {
                  node_modules = packages.default.node_modules.override { hash = nodeModulesHashes.${arch}; };
                };
                desktop = packages.desktop.override { opencode = cli; };
              in
              packages
              // {
                default = cli;
                opencode = cli;
                inherit desktop;
                opencode-desktop = desktop;
              }
            else
              packages
          ) input.packages;
        };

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

      localOverlays = [
        unzipOverlay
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
