{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.modules.development.ollama;
  gpu = config.modules.core.gpu;
  ollamaPackage =
    if gpu.acceleration == "cuda" then
      pkgs.ollama-cuda.override {
        cudaPackages = gpu.cudaPackages;
      }
    else if gpu.acceleration == "rocm" then
      pkgs.ollama-rocm.override {
        rocmGpuTargets = gpu.rocmTargets;
      }
    else if gpu.acceleration == "vulkan" then
      let
        # Workaround: Supply Ollama's pinned llama.cpp shaderc sources to the Vulkan sandbox.
        # Remove when the pinned Nixpkgs recipe configures Shaderc offline.
        shadercSources = import ../core/shaderc-sources.nix { inherit lib pkgs; };
      in
      pkgs.ollama-vulkan.overrideAttrs (old: {
        nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.python3 ];
        cmakeFlags = (old.cmakeFlags or [ ]) ++ [
          (lib.cmakeFeature "GGML_VULKAN_SHADERC_SOURCE_DIR" shadercSources.outPath)
        ];
      })
    else
      pkgs.ollama;
in
{
  options.modules.development.ollama = {
    enable = lib.mkEnableOption "Ollama configuration";
    enableService = lib.mkEnableOption "Ollama Linux user service";
    host = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "0.0.0.0";
      description = ''
        Address the Linux daemon listens on; null keeps Home Manager's loopback
        default. Ollama serves without authentication, so an exposed value
        publishes an open inference endpoint to the network.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      (lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        services.ollama = {
          enable = cfg.enableService;
          package = lib.mkDefault ollamaPackage;
          environmentVariables = lib.mkIf config.services.ollama.enable (
            {
              OLLAMA_CONTEXT_LENGTH = lib.mkDefault (toString (128 * 1024));
              OLLAMA_FLASH_ATTENTION = lib.mkDefault "1";
              OLLAMA_KV_CACHE_TYPE = lib.mkDefault "q8_0";
            }
            # Integrated Vulkan GPUs need explicit opt-in. Leave the flag
            # unset for CUDA and ROCm so their upstream device policies apply;
            # a host preferring its discrete device overrides it with lib.mkForce.
            // lib.optionalAttrs (gpu.acceleration == "vulkan") {
              OLLAMA_IGPU_ENABLE = lib.mkDefault "1";
            }
          );
        }
        // lib.optionalAttrs (cfg.host != null) {
          host = cfg.host;
        };

        home.packages = lib.optional (!config.services.ollama.enable) config.services.ollama.package;

        systemd.user.services = lib.mkIf config.services.ollama.enable {
          ollama.Service = {
            Type = "exec";
            Restart = "on-failure";
            RestartSec = 3;
          };
        };
      })
      (lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        home.file.".Brewfile".text = lib.mkAfter ''
          brew "ollama", restart_service: true
        '';
      })
    ]
  );
}
