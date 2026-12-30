{
  pkgs,
  nixpkgs,
  home-manager,
  inputs,
}:
let
  lib = pkgs.lib;
  platformPkgs = lib.genAttrs [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ] (
    system:
    import nixpkgs {
      inherit system;
      config.allowUnfree = true;
    }
  );
  linuxPkgs = platformPkgs.x86_64-linux;
  evaluate =
    {
      system ? "x86_64-linux",
      overlays ? [ ],
      driver ? "615.71.09",
      status ? "ok",
      capabilities ? "8.9",
      configuredCapabilities ? [ ],
      modules ? [ "nvidia" ],
      render ? false,
      kfd ? false,
      targets ? "",
      snapshotComplete ? true,
      enable ? true,
      vendor ? "auto",
      nixos ? false,
    }:
    let
      configuredPkgs =
        if configuredCapabilities == [ ] then
          platformPkgs.${system}
        else
          platformPkgs.${system}.extend (
            _: previous: {
              config = previous.config // {
                cudaCapabilities = configuredCapabilities;
              };
            }
          );
      fixturePkgs = if overlays == [ ] then configuredPkgs else configuredPkgs.appendOverlays overlays;
      environment = {
        NIX_GPU_NVIDIA_DRIVER_VERSION = driver;
        NIX_GPU_CUDA_PROBE_STATUS = status;
        NIX_GPU_CUDA_CAPABILITIES = capabilities;
        NIX_GPU_ROCM_TARGETS = targets;
        NIX_GPU_SYSFS_SNAPSHOT = if snapshotComplete then "1" else "";
      };
      shadow = builtins // {
        getEnv = name: environment.${name} or "";
        pathExists =
          path:
          let
            p = toString path;
          in
          if p == "/etc/NIXOS" then
            nixos
          else if p == "/dev/dri" then
            render
          else if p == "/dev/kfd" then
            kfd
          else
            builtins.elem p (map (name: "/sys/module/${name}") modules);
        readDir = path: if toString path == "/dev/dri" then { renderD128 = "unknown"; } else { };
        fetchurl = _: throw "GPU policy must consume the native snapshot, not fetch host files";
      };
      result = lib.evalModules {
        specialArgs.pkgs = fixturePkgs;
        modules = [
          (builtins.scopedImport { builtins = shadow; } ../home-manager/modules/core/gpu.nix)
          {
            options.targets.genericLinux.gpu.nvidia = lib.mkOption {
              type = lib.types.attrs;
              default = { };
            };
            config.modules.core.gpu = { inherit enable vendor; };
          }
        ];
      };
    in
    result.config.modules.core.gpu;
  modern = evaluate { };
  blackwell = evaluate {
    capabilities = "8.9,12.0,12.1";
    configuredCapabilities = [
      "8.9"
      "12.0"
      "12.1"
    ];
  };
  legacy = evaluate {
    driver = "580.126.20";
    capabilities = "6.1,7.0,8.9";
  };
  configuredLegacy = evaluate {
    configuredCapabilities = [ "6.1" ];
  };
  rocm = evaluate {
    modules = [ "amdgpu" ];
    kfd = true;
    targets = "gfx90a,gfx9999";
  };
  fixedScopeTargets = name: capabilities: _: previous: {
    ${name} = previous.${name}.override {
      config = previous.config // {
        cudaCapabilities = capabilities;
      };
    };
  };
  capturedScope = evaluate {
    overlays = [ (fixedScopeTargets "cudaPackages_13_4" [ "9.0" ]) ];
  };
  invalidCapturedScope = evaluate {
    overlays = [
      (fixedScopeTargets "cudaPackages_13_4" [ "9.0" ])
      (fixedScopeTargets "cudaPackages_13_3" [ "6.1" ])
    ];
  };
  capturedConfigured = evaluate {
    configuredCapabilities = [ "9.0" ];
    overlays = [ (fixedScopeTargets "cudaPackages_13_4" [ "8.9" ]) ];
  };
  blockedScope = evaluate {
    driver = "560.35.05";
    render = true;
    overlays = [ (fixedScopeTargets "cudaPackages_12_6" [ "9.0" ]) ];
  };
  mixedJetson = evaluate {
    system = "aarch64-linux";
    driver = "575.57.08";
    configuredCapabilities = [ "8.7" ];
    render = true;
  };
  mixedBeforeSbsa = evaluate {
    system = "aarch64-linux";
    driver = "595.71.04";
    configuredCapabilities = [ "8.7" ];
    render = true;
  };
  mixedSbsa = evaluate {
    system = "aarch64-linux";
    driver = "595.71.05";
    configuredCapabilities = [ "8.7" ];
  };
  mixedThorAda = evaluate {
    system = "aarch64-linux";
    driver = "580.126.20";
    configuredCapabilities = [ "11.0" ];
  };
  jetson = evaluate {
    system = "aarch64-linux";
    driver = "580.126.20";
    capabilities = "8.7";
  };
  consumerCudaArchitectures =
    gpu:
    let
      package = gpu.cudaPackages.pkgs.llama-cpp.override { cudaSupport = true; };
      flag = lib.findFirst (lib.hasPrefix "-DCMAKE_CUDA_ARCHITECTURES") "" package.cmakeFlags;
    in
    lib.splitString ";" (lib.last (lib.splitString "=" flag));
  colibriEngines =
    system: gpu:
    (lib.evalModules {
      specialArgs = {
        inherit inputs;
        pkgs = platformPkgs.${system};
      };
      modules = [
        ../home-manager/modules/core/lib.nix
        ../home-manager/modules/development/colibri.nix
        {
          options.modules.core.gpu = lib.mkOption {
            type = lib.types.attrs;
            default = gpu;
          };
          options.home.packages = lib.mkOption {
            type = lib.types.listOf lib.types.package;
            default = [ ];
          };
        }
      ];
    }).config.modules.development.colibri.package.engines;
  colibriPatches = (colibriEngines "x86_64-linux" { acceleration = "default"; }).patches;
  colibriHipSyntax = colibriEngines "x86_64-linux" {
    acceleration = "rocm";
    rocmTargets = [ "gfx1201" ];
  };
  pascalGp100 = evaluate {
    driver = "580.196.07";
    capabilities = "6.0";
  };
  pascalCuda = pascalGp100.cudaPackages;
  pascalNvcc = pascalCuda.cuda_nvcc.__spliced.buildHost or pascalCuda.cuda_nvcc;
  canCompileGpuObjects = pkgs.stdenv.hostPlatform.isLinux && pkgs.stdenv.hostPlatform.isx86_64;
  colibriPlans =
    lib.concatLists (
      lib.mapAttrsToList
        (
          system: scenarios:
          lib.mapAttrsToList (name: gpu: {
            inherit name system gpu;
            backend = "cuda";
          }) scenarios
        )
        {
          x86_64-linux = {
            inherit
              modern
              blackwell
              legacy
              configuredLegacy
              capturedScope
              capturedConfigured
              pascalGp100
              ;
            pascal = evaluate {
              driver = "580.196.07";
              capabilities = "6.1";
            };
            pre128 = evaluate { driver = "560.35.05"; };
          };
          aarch64-linux = {
            inherit jetson mixedSbsa mixedThorAda;
          };
        }
    )
    ++
      map
        (system: {
          inherit system;
          name = "cpu";
          backend = "cpu";
          gpu = {
            acceleration = "default";
          };
        })
        [
          "x86_64-linux"
          "aarch64-linux"
        ]
    ++ [
      {
        name = "metal";
        system = "aarch64-darwin";
        backend = "metal";
        gpu = throw "Metal must not evaluate CUDA policy";
      }
      {
        name = "vulkan";
        system = "x86_64-linux";
        backend = "vulkan";
        gpu = {
          acceleration = "vulkan";
        };
      }
    ]
    ++
      lib.mapAttrsToList
        (
          name:
          {
            targets,
            noWmma ? false,
            wave64 ? false,
          }:
          {
            inherit name noWmma wave64;
            system = "x86_64-linux";
            backend = "rocm";
            gpu = {
              acceleration = "rocm";
              rocmTargets = targets;
            };
          }
        )
        {
          rocm-mixed = {
            targets = [
              "gfx906"
              "gfx1030"
              "gfx1201"
            ];
            noWmma = true;
          };
          rocm-rdna3 = {
            targets = [ "gfx1102" ];
            wave64 = true;
          };
          rocm-rdna4.targets = [ "gfx1201" ];
        };
  colibriPlanChecks = lib.concatMapStringsSep "\n" (
    {
      name,
      system,
      gpu,
      backend,
      noWmma ? false,
      wave64 ? false,
    }:
    let
      isDarwin = platformPkgs.${system}.stdenv.hostPlatform.isDarwin;
      isCuda = backend == "cuda";
      cudaCapabilities = gpu.cudaPackages.flags.cudaCapabilities;
      fp4Gencode = lib.concatStringsSep " " (
        lib.optional (builtins.elem "12.0" cudaCapabilities) "-gencode arch=compute_120a,code=sm_120a"
        ++ lib.optional (builtins.elem "12.1" cudaCapabilities) "-gencode arch=compute_121a,code=sm_121a"
      );
      cpuArch = if platformPkgs.${system}.stdenv.hostPlatform.isx86_64 then "x86-64-v3" else "armv8-a";
      buildPhase = (colibriEngines system gpu).buildPhase;
    in
    ''
      echo "Colibri install plan: ${system}/${name}"
      (
        runHook() { :; }
        cp() { printf 'cp %s\n' "$*"; }
        mkdir() { :; }
        make() {
          command make "$@" --dry-run ${lib.optionalString isCuda "NVCC=true "}TRIPLET=${system} \
            UNAME_S=${if isDarwin then "Darwin" else "Linux"} \
            UNAME_M=${if isDarwin then "arm64" else lib.head (lib.splitString "-" system)}
        }
        ${builtins.unsafeDiscardStringContext buildPhase}
      ) > build-plan
      if [[ -e $COLIBRI_NVIDIA_SMI_LOG ]]; then
        printf 'Unexpected nvidia-smi probe in Colibri install plan: %s\n' \
          ${lib.escapeShellArg "${system}/${name}"} >&2
        cat "$COLIBRI_NVIDIA_SMI_LOG" >&2
        exit 1
      fi
      ${
        if isCuda then
          ''
            grep '^"true" .* -c .*\.cu -o ' build-plan > cuda-commands
            test "$(wc -l < cuda-commands)" -ge 5
            v4Command=$(grep ' -c backend_cuda_dsv4.cu ' cuda-commands)
            fp4Command=$(grep ' -c cuda_fp4.cu ' cuda-commands)
            ${lib.optionalString (name == "pascalGp100") ''
              nemoCommand=$(grep ' -c nemochonk_cuda.cu ' cuda-commands)
              if [[ " $nemoCommand " != *' -gencode=arch=compute_60,code=sm_60 '* ]]; then
                printf '%s\n' "Missing sm_60 in the NemoChonk CUDA command: $nemoCommand" >&2
                exit 1
              fi
            ''}
            standardTargets=$(cudaTargets <<< ${lib.escapeShellArg gpu.cudaPackages.flags.gencodeString})
            fp4Targets=$(cudaTargets <<< ${lib.escapeShellArg fp4Gencode})
            while IFS= read -r command; do
              if [[ $command == "$fp4Command" && -n $fp4Targets ]]; then
                [[ $command == *-DCOLI_FP4_SM120A* ]]
                expectedTargets=$fp4Targets
              else
                [[ $command != *-DCOLI_FP4_SM120A* ]]
                expectedTargets=$standardTargets
              fi
              if [[ $(cudaTargets <<< "$command") != "$expectedTargets" ]]; then
                printf 'Unexpected %s CUDA targets (expected %s): %s\n' \
                  ${lib.escapeShellArg "${system}/${name}"} "$expectedTargets" "$command" >&2
                exit 1
              fi
              if [[ $command == *' -arch='* ||
                    $command == *glibc_c23_math_compat.h* ]]; then
                printf '%s\n' "Unexpected ${system}/${name} CUDA command: $command" >&2
                exit 1
              fi
            done < cuda-commands
            if [[ $v4Command == *-DCOLI_DSV4_NO_TC* ]]; then
              test ${lib.boolToString (gpu.cudaPackages.cudaOlder "12.8")} = true
            else
              test ${lib.boolToString (gpu.cudaPackages.cudaOlder "12.8")} = false
            fi
          ''
        else
          ''
            engineCommand=$(grep ' colibri.c .* -o colibri ' build-plan)
            if [[ $engineCommand == *-DCOLI_CUDA* && ${backend} != "rocm" ]]; then
              printf '%s\n' "Unexpected CUDA backend in ${system}/${name}: $engineCommand" >&2
              exit 1
            fi
            ${
              if backend == "metal" then
                ''
                  [[ $engineCommand == *-DCOLI_METAL* ]]
                  [[ $engineCommand != *-march=* && $engineCommand != *-mcpu=* ]]
                  grep -q ' -c backend_metal.mm -o backend_metal.o' build-plan
                ''
              else if backend == "rocm" then
                ''
                  for source in backend_cuda backend_cuda_ink backend_cuda_dsv4; do
                    compile=$(grep " -c $source.cu " build-plan)
                    [[ $compile == *'/bin/hipcc"'* ]]
                    for target in ${lib.escapeShellArgs gpu.rocmTargets}; do
                      [[ $compile == *"--offload-arch=$target "* ]]
                    done
                    if [[ $compile == *-DCOLI_HIP_NO_WMMA* ]]; then
                      test ${lib.boolToString noWmma} = true
                    else
                      test ${lib.boolToString noWmma} = false
                    fi
                  done
                  v4Command=$(grep ' -c backend_cuda_dsv4.cu ' build-plan)
                  [[ $v4Command == *-DCOLI_DSV4_NO_TC* ]]
                  if [[ $v4Command == *-mwavefrontsize64* ]]; then
                    test ${lib.boolToString wave64} = true
                  else
                    test ${lib.boolToString wave64} = false
                  fi
                  inkCommand=$(grep ' inkling.c .* -o inkling ' build-plan)
                  [[ $inkCommand == *' backend_cuda_ink.o '* &&
                     $inkCommand == *' cu_tier.o '* &&
                     $inkCommand == *-lamdhip64* ]]
                ''
              else if backend == "vulkan" then
                ''
                  [[ $engineCommand == *-DCOLI_VULKAN* ]]
                  grep -q -- '-ldl' build-plan
                  grep -q 'cp c/shaders/.*\.spv' build-plan
                  grep -q 'lib/colibri/shaders' build-plan
                ''
              else
                ''
                  [[ $engineCommand == *" -march=${cpuArch} "* ]]
                  [[ $engineCommand != *-DCOLI_METAL* ]]
                ''
            }
          ''
      }
    ''
  ) colibriPlans;
  hostConfiguration =
    nixos:
    let
      shadow = builtins // {
        pathExists =
          path:
          let
            p = toString path;
          in
          nixos && (p == "/etc/NIXOS" || p == "/sys/module/nvidia");
        getEnv =
          name:
          {
            NIX_GPU_NVIDIA_DRIVER_VERSION = "615.71.09";
            NIX_GPU_CUDA_PROBE_STATUS = "ok";
            NIX_GPU_CUDA_CAPABILITIES = "8.9";
          }
          .${name} or "";
        fetchurl = _: throw "NixOS must not fetch a non-NixOS NVIDIA driver";
      };
      actualHome = builtins.scopedImport { builtins = shadow; } ../home-manager/home.nix {
        inherit lib inputs;
        pkgs = linuxPkgs;
        config = { };
        profile = "desktop";
        username = "gpu-check";
      };
    in
    (home-manager.lib.homeManagerConfiguration {
      pkgs = linuxPkgs;
      modules = [
        (builtins.scopedImport { builtins = shadow; } ../home-manager/modules/core/gpu.nix)
        {
          inherit (actualHome) home targets;
          modules.core.gpu.enable = true;
        }
      ];
    }).config;
  nixosConfig = hostConfiguration true;
  genericConfig = hostConfiguration false;
  check = label: condition: lib.assertMsg condition "GPU regression: ${label}";
in
assert lib.all (condition: condition) [
  (check "modern GPU uses CUDA 13.4" (
    modern.acceleration == "cuda" && modern.cudaPackages.cudaMajorMinorVersion == "13.4"
  ))
  (check "Ada and Blackwell share the configured CUDA 13.4 scope" (
    blackwell.acceleration == "cuda"
    && blackwell.cudaPackages.cudaMajorMinorVersion == "13.4"
    &&
      blackwell.cudaPackages.flags.cudaCapabilities == [
        "8.9"
        "12.0"
        "12.1"
      ]
  ))
  (check "mixed legacy and modern GPUs retain CUDA" (
    legacy.acceleration == "cuda"
    && legacy.cudaPackages.cudaMajorMinorVersion == "12.9"
    && lib.all (capability: builtins.elem capability legacy.cudaPackages.flags.cudaCapabilities) [
      "6.1"
      "7.0"
      "8.9"
    ]
  ))
  (check "explicit legacy targets do not fail on a newer toolkit" (
    configuredLegacy.acceleration == "cuda"
    && configuredLegacy.cudaPackages.cudaMajorMinorVersion == "12.9"
    && builtins.elem "6.1" configuredLegacy.cudaPackages.flags.cudaCapabilities
    && builtins.elem "8.9" configuredLegacy.cudaPackages.flags.cudaCapabilities
  ))
  (check "nested CUDA consumers build every legacy target" (
    lib.all (architecture: builtins.elem architecture (consumerCudaArchitectures legacy)) [
      "61"
      "70"
      "89"
    ]
    && lib.all (architecture: builtins.elem architecture (consumerCudaArchitectures configuredLegacy)) [
      "61"
      "89"
    ]
  ))
  (check "captured scope targets select the next usable toolkit" (
    capturedScope.acceleration == "cuda"
    && capturedScope.cudaPackages.cudaMajorMinorVersion == "13.3"
    && builtins.elem "89" (consumerCudaArchitectures capturedScope)
  ))
  (check "invalid captured metadata does not block an older usable scope" (
    invalidCapturedScope.acceleration == "cuda"
    && invalidCapturedScope.cudaPackages.cudaMajorMinorVersion == "13.2"
    && builtins.elem "89" (consumerCudaArchitectures invalidCapturedScope)
  ))
  (check "captured scope cannot silently drop configured targets" (
    capturedConfigured.acceleration == "cuda"
    &&
      lib.all (architecture: builtins.elem architecture (consumerCudaArchitectures capturedConfigured))
        [
          "89"
          "90"
        ]
  ))
  (check "blocked final scope retains the Vulkan fallback" (blockedScope.acceleration == "vulkan"))
  (check "incompatible Jetson and SBSA targets fall back" (
    mixedJetson.acceleration == "vulkan"
    && !(builtins.elem "8.7" mixedJetson.cudaPackages.flags.cudaCapabilities)
  ))
  (check "Orin and Ada fall back below the CUDA 13.2 driver floor" (
    mixedBeforeSbsa.acceleration == "vulkan"
  ))
  (check "Orin and Ada use the unified SBSA toolkit at the CUDA 13.2 driver floor" (
    mixedSbsa.acceleration == "cuda"
    && mixedSbsa.cudaPackages.cudaMajorMinorVersion == "13.2"
    && mixedSbsa.cudaPackages.backendStdenv.hostRedistSystem == "linux-sbsa"
    && lib.all (architecture: builtins.elem architecture (consumerCudaArchitectures mixedSbsa)) [
      "87"
      "89"
    ]
  ))
  (check "Thor and Ada retain CUDA 13.0 SBSA support" (
    mixedThorAda.acceleration == "cuda"
    && mixedThorAda.cudaPackages.cudaMajorMinorVersion == "13.0"
    && mixedThorAda.cudaPackages.backendStdenv.hostRedistSystem == "linux-sbsa"
    && lib.all (architecture: builtins.elem architecture (consumerCudaArchitectures mixedThorAda)) [
      "110"
      "89"
    ]
  ))
  (check "Orin skips unsupported CUDA 13 scopes and retains the Jetson redistributable" (
    jetson.acceleration == "cuda"
    && jetson.cudaPackages.cudaMajorMinorVersion == "12.9"
    && jetson.cudaPackages.backendStdenv.hostRedistSystem == "linux-aarch64"
    && builtins.elem "87" (consumerCudaArchitectures jetson)
  ))
  (check "Jetson targets require the ARM host platform" (
    (evaluate {
      capabilities = "8.7";
      render = true;
    }).acceleration == "vulkan"
  ))
  (check "CUDA 12.8 update boundary" (
    (evaluate { driver = "570.211.00"; }).cudaPackages.cudaMajorMinorVersion == "12.6"
    && (evaluate { driver = "570.211.01"; }).cudaPackages.cudaMajorMinorVersion == "12.8"
  ))
  (check "CUDA 13.2 update boundary" (
    (evaluate { driver = "595.71.04"; }).cudaPackages.cudaMajorMinorVersion == "13.1"
    && (evaluate { driver = "595.71.05"; }).cudaPackages.cudaMajorMinorVersion == "13.2"
  ))
  (check "old driver falls back to Vulkan" (
    (evaluate {
      driver = "560.35.04";
      render = true;
    }).acceleration == "vulkan"
  ))
  (check "unsupported hardware fails closed" (
    (evaluate { capabilities = "99.0"; }).acceleration == "default"
  ))
  (check "unsupported explicit target has a safe fallback scope" (
    let
      gpu = evaluate { configuredCapabilities = [ "99.0" ]; };
    in
    gpu.acceleration == "default" && !(builtins.elem "99.0" gpu.cudaPackages.flags.cudaCapabilities)
  ))
  (check "only complete successful capability snapshots enable CUDA" (
    lib.all (snapshot: (evaluate snapshot).acceleration == "default") [
      {
        status = "";
        capabilities = "";
      }
      { status = ""; }
      { status = "failed"; }
      { status = "unavailable"; }
      { status = "unknown"; }
      { capabilities = ""; }
      { capabilities = "8.9,bad"; }
      { capabilities = "8.9,"; }
    ]
  ))
  (check "unprobed NVIDIA can still use Vulkan" (
    (evaluate {
      status = "";
      render = true;
    }).acceleration == "vulkan"
  ))
  (check "AMD snapshot preserves supported hexadecimal targets" (
    rocm.acceleration == "rocm" && rocm.rocmTargets == [ "gfx90a" ]
  ))
  (check "AMD gfx1201 selects ROCm over Vulkan" (
    let
      gpu = evaluate {
        modules = [ "amdgpu" ];
        kfd = true;
        render = true;
        targets = "gfx1201";
      };
    in
    gpu.acceleration == "rocm" && gpu.rocmTargets == [ "gfx1201" ]
  ))
  # The install plans below bypass the module's `clr.gpuTargets` filter, so a
  # nixpkgs bump dropping one of their targets would otherwise still pass while
  # the real host silently falls back to Vulkan.
  (check "ROCm install plan targets are supported by the pinned package set" (
    let
      supported = platformPkgs.x86_64-linux.rocmPackages.clr.gpuTargets;
      planned = lib.unique (
        lib.concatMap (plan: plan.gpu.rocmTargets) (lib.filter (plan: plan.backend == "rocm") colibriPlans)
      );
    in
    lib.all (target: builtins.elem target supported) planned
  ))
  (check "unsupported AMD targets retain Vulkan and CPU fallbacks" (
    let
      amd =
        render:
        evaluate {
          modules = [ "amdgpu" ];
          kfd = true;
          targets = "gfx9999";
          inherit render;
        };
    in
    (amd true).rocmTargets == [ ]
    && (amd true).acceleration == "vulkan"
    && (amd false).acceleration == "default"
  ))
  (check "unsupported ROCm compiler platforms retain Vulkan and CPU fallbacks" (
    let
      arm =
        render:
        evaluate {
          system = "aarch64-linux";
          modules = [ "amdgpu" ];
          kfd = true;
          targets = "gfx90a";
          snapshotComplete = false;
          inherit render;
        };
    in
    (arm true).acceleration == "vulkan" && (arm false).acceleration == "default"
  ))
  (check "AMD without KFD falls back to Vulkan without a snapshot" (
    (evaluate {
      modules = [ "amdgpu" ];
      targets = "gfx90a";
      render = true;
      snapshotComplete = false;
    }).acceleration == "vulkan"
  ))
  (check "snapshot without AMD targets keeps the Vulkan fallback" (
    (evaluate {
      modules = [ "amdgpu" ];
      kfd = true;
      render = true;
      targets = "";
    }).acceleration == "vulkan"
  ))
  (check "incomplete KFD snapshots reject a ROCm-capable host" (
    let
      gpu =
        targets:
        evaluate {
          modules = [ "amdgpu" ];
          kfd = true;
          render = true;
          snapshotComplete = false;
          inherit targets;
        };
    in
    !(builtins.tryEval (gpu "").acceleration).success
    && !(builtins.tryEval (gpu "gfx1201").acceleration).success
  ))
  (check "missing KFD snapshot leaves unrelated GPU policies usable" (
    let
      host = {
        modules = [ "amdgpu" ];
        kfd = true;
        render = true;
        snapshotComplete = false;
      };
      mixed = evaluate (
        host
        // {
          modules = [
            "amdgpu"
            "nvidia"
          ];
        }
      );
    in
    (evaluate (host // { enable = false; })).acceleration == "default"
    && (evaluate (host // { vendor = "none"; })).acceleration == "default"
    && (evaluate (host // { system = "aarch64-darwin"; })).acceleration == "default"
    && mixed.acceleration == "cuda"
  ))
  (check "Intel render node selects Vulkan" (
    (evaluate {
      modules = [ "xe" ];
      render = true;
    }).acceleration == "vulkan"
    && (evaluate { modules = [ "xe" ]; }).acceleration == "default"
  ))
  (check "NixOS does not provision non-NixOS drivers" (
    !nixosConfig.targets.genericLinux.gpu.enable
    && !(nixosConfig.home.activation ? checkExistingGpuDrivers)
    && !nixosConfig.targets.genericLinux.gpu.nvidia.enable
    && nixosConfig.modules.core.gpu.acceleration == "cuda"
  ))
  (check "Generic Linux retains driver provisioning" (
    genericConfig.targets.genericLinux.gpu.enable
    && genericConfig.home.activation ? checkExistingGpuDrivers
  ))
];
pkgs.runCommandLocal "check-gpu-integration"
  {
    nativeBuildInputs = [
      pkgs.bash
      pkgs.coreutils
      pkgs.gnumake
      pkgs.patch
      pkgs.python3
      pkgs.shellcheck
    ]
    ++ lib.optional canCompileGpuObjects pascalNvcc;
  }
  ''
    shellcheck ${../scripts/gpu-env.sh}
    cp ${../scripts/gpu-env.sh} gpu-env.sh
    cp ${../scripts/gpu-kfd-snapshot.py} gpu-kfd-snapshot.py
    bash ${./gpu-probe.sh} ./gpu-env.sh
    python3 -B ${./gpu-kfd-snapshot-test.py} ./gpu-kfd-snapshot.py
    # Inspect the full install plans without running their compilers or artifact copies.
    # Discarded store references above are only printed by make's dry run.
    cp -R ${inputs.colibri}/c c
    chmod -R u+w c
    for patchFile in ${lib.escapeShellArgs (map (patch: "${patch}") colibriPatches)}; do
      patchLog=$(patch -p1 --batch --forward --fuzz=0 < "$patchFile") || {
        printf '%s\n' "$patchLog" >&2
        exit 1
      }
      printf '%s\n' "$patchLog"
      if [[ $patchLog == *offset* ]]; then
        exit 1
      fi
    done
    # DeepSeek V4's recursive dry runs need the parent Makefile's CUDA and
    # Metal prerequisites to exist, although make --dry-run does not write them.
    touch c/{backend_cuda,cuda_chain,cu_xb,cu_tier,cuda_fp4}.o
    touch c/{vk_metal,vk_metal_tier,vk_tier_metal,vk_metal_stubs,qwen36_metal}.o
    cudaTargets() {
      awk '{
        for (i = 1; i <= NF; i++) {
          if ($i ~ /^-gencode=/) printf "%s%s", sep, substr($i, 10)
          else if ($i == "-gencode") printf "%s%s", sep, $(++i)
          else continue
          sep = " "
        }
      }'
    }
    mkdir probe-bin
    cat > probe-bin/nvidia-smi <<'EOF'
    #!${pkgs.bash}/bin/bash
    printf '%s\n' "$*" >> "$COLIBRI_NVIDIA_SMI_LOG"
    exit 1
    EOF
    chmod +x probe-bin/nvidia-smi
    export COLIBRI_NVIDIA_SMI_LOG="$PWD/nvidia-smi.log"
    export PATH="$PWD/probe-bin:$PATH"
    ${colibriPlanChecks}
    ${lib.optionalString canCompileGpuObjects ''
      # Compile one unoptimized sm_60 object. The dry run above checks the full target list.
      NVCC_PREPEND_FLAGS="-ccbin ${pascalCuda.backendStdenv.cc}/bin/g++ -I${pascalCuda.cuda_cudart}/include -I${pascalCuda.cccl}/include" \
        NVCC_APPEND_FLAGS="-O0 -G" \
        make -C c TRIPLET=x86_64-linux UNAME_S=Linux UNAME_M=x86_64 \
          CUDA=1 CUDA_ARCH=explicit CUDA_GLIBC_MATH_COMPAT=0 \
          NVCC=${pascalNvcc}/bin/nvcc CUDA_GENCODE=-gencode=arch=compute_60,code=sm_60 \
          nemochonk_cuda.o
      test -s c/nemochonk_cuda.o
      echo COLIBRI_PASCAL_OBJECT_OK

      # Check the HIP fixes without code generation, linking, or a GPU.
      rm c/cu_xb.o
      checkHipSyntax() {
        make -C c TRIPLET=x86_64-linux UNAME_S=Linux UNAME_M=x86_64 ${colibriHipSyntax.makeArgs} \
          --eval='override export HIPCC_COMPILE_FLAGS_APPEND += -fsyntax-only -nogpulib' "$@"
      }
      checkHipSyntax backend_cuda_ink.o cu_xb.o
      checkHipSyntax -f Makefile.deepseek-v4 backend_cuda_dsv4.o
      if [[ -e $COLIBRI_NVIDIA_SMI_LOG ]]; then
        printf 'Unexpected nvidia-smi probe in Colibri object checks\n' >&2
        cat "$COLIBRI_NVIDIA_SMI_LOG" >&2
        exit 1
      fi
      echo COLIBRI_HIP_SYNTAX_OK
    ''}
    echo COLIBRI_CUDA_TARGETS_OK
    echo GPU_POLICY_OK
    touch "$out"
  ''
