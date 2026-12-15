{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.modules.development.colibri;
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;

  src = inputs.colibri;

  colibriVersion =
    let
      match = builtins.match ''.*__version__ = "([^"]*)".*'' (builtins.readFile "${src}/c/version.py");
    in
    if match == null then "0" else builtins.head match;

  # Runtime for the `coli` launcher and the offline converter/oracle tools.
  pythonEnv = pkgs.python3.withPackages (
    ps: with ps; [
      torch
      safetensors
      huggingface-hub
      numpy
      pillow
      pypdf
      tokenizers
      datasets
    ]
  );

  # omp.h (dev output) + libomp.dylib (out) under one prefix for the Makefile's OMPDIR probe.
  colibriOmp = pkgs.symlinkJoin {
    name = "colibri-openmp";
    paths = [
      pkgs.llvmPackages.openmp
      pkgs.llvmPackages.openmp.dev
    ];
  };

  # Per-platform knobs: extra inputs, `make` args, and an optional pre-make line.
  darwinBuild = {
    extraBuildInputs = [
      pkgs.llvmPackages.openmp
      pkgs.apple-sdk_15 # macOS 15 SDK: enables the Metal residency-set path
    ];
    extraNativeBuildInputs = [ ];
    preMake = "";
    makeArgs = "ARCH= METAL=1 OMPDIR=${colibriOmp}"; # ARCH= keeps the build portable (no -mcpu=native)
    installShaders = false;
    rpathExtra = "";
  };

  cudaBuild =
    let
      cudaPackages = config.modules.core.gpu.cudaPackages;
      cudaNvcc = cudaPackages.cuda_nvcc.__spliced.buildHost or cudaPackages.cuda_nvcc;
      hostCxx = "${cudaPackages.backendStdenv.cc}/bin/g++";
      cudaProfilerApi = cudaPackages.cuda_profiler_api;
      libcublas = cudaPackages.libcublas;
      # CUDA=1 resolves cudart, cuda_profiler_api.h, cuBLAS, and cuBLASLt through CUDA_HOME.
      cudaHome = pkgs.symlinkJoin {
        name = "colibri-cuda-home";
        paths = [
          cudaPackages.cuda_cudart
          cudaProfilerApi.include
          libcublas.include
          libcublas.lib
        ];
        postBuild = ''[ -e "$out/lib64" ] || ln -s lib "$out/lib64"'';
      };
    in
    {
      extraBuildInputs = [
        cudaPackages.cuda_cudart
        cudaProfilerApi
        libcublas
        pkgs.stdenv.cc.cc.lib
      ];
      extraNativeBuildInputs = [ pkgs.autoAddDriverRunpath ]; # RUNPATH += /run/opengl-driver/lib for libcuda.so.1
      preMake = ''export NVCC_PREPEND_FLAGS="-ccbin ${hostCxx}"''; # host g++ without clobbering NVCCFLAGS
      # Use the upstream opt-out to keep the Nixpkgs CUDA/glibc declarations.
      # Both Makefiles need the selected scope's SASS/PTX targets, not native probes.
      # With CUDA 12.x, all-major emits sm_50, which cannot compile upstream's __hfma2 calls.
      # Workaround: block-scaled cuBLASLt requires CUDA 12.8.
      # Remove when upstream automatically disables tensor cores on older toolkits.
      makeArgs =
        "ARCH=${archBaseline} CUDA=1 CUDA_GLIBC_MATH_COMPAT=0 CUDA_HOME=${cudaHome} NVCC=${cudaNvcc}/bin/nvcc"
        + " ${lib.escapeShellArg "CUDA_GENCODE=${cudaPackages.flags.gencodeString}"}"
        + " ${lib.escapeShellArg "V4_CUDA_GENCODE=${cudaPackages.flags.gencodeString}"}"
        + lib.optionalString (cudaPackages.cudaOlder "12.8") " NO_TC=1";
      installShaders = false;
      rpathExtra = "";
    };

  archBaseline = if pkgs.stdenv.hostPlatform.isx86_64 then "x86-64-v3" else "armv8-a";

  rocmBuild =
    let
      rocmPackages = pkgs.rocmPackages;
      hipcc = "${rocmPackages.clr}/bin/hipcc";
      # ROCM_HOME holds the HIP headers, runtime and device bitcode; clr's wrapped
      # hipcc resolves its clang and device library path through its own env.
      rocmHome = pkgs.symlinkJoin {
        name = "colibri-rocm-home";
        paths = [
          rocmPackages.hipcc
          rocmPackages.rocm-runtime
          rocmPackages.rocm-device-libs
          rocmPackages.clr
          rocmPackages.rocwmma
        ];
      };
      # Workaround: backend_cuda_ink.cu and backend_cuda_dsv4.cu include CUDA headers
      # (<cuda_runtime.h>, <cuda_fp8.h>, <cublasLt.h>, ...) directly instead of routing
      # through backend_gpu_compat.h, so hipcc cannot compile them without these shims.
      # Upstream's own ROCm recipe (JustVugg/colibri PR #1756) supplies the same set.
      # Remove when the selected source compiles both files under hipcc directly.
      cudaShims = pkgs.runCommand "colibri-cuda-shims" { } ''
        mkdir -p "$out"
        cp -r ${../../../patches/colibri-cuda-shims}/. "$out"/
      '';
      offloadArchs = lib.concatMapStringsSep " " (
        a: "--offload-arch=${a}"
      ) config.modules.core.gpu.rocmTargets;
    in
    {
      extraBuildInputs = [
        rocmPackages.rocm-runtime
        rocmPackages.rocm-device-libs
        rocmPackages.clr
        rocmPackages.rocwmma
        pkgs.stdenv.cc.cc.lib
      ];
      extraNativeBuildInputs = [ pkgs.autoAddDriverRunpath ]; # RUNPATH += /run/opengl-driver/lib for libamdhip64.so.1
      preMake = "";
      installShaders = false;
      rpathExtra = "";
      makeArgs =
        "ARCH=${archBaseline} HIP=1 ROCM_HOME=${rocmHome} HIPCC=${hipcc}"
        + " HIP_ARCH=${lib.escapeShellArg (lib.concatStringsSep " " config.modules.core.gpu.rocmTargets)}"
        + " HIPCC_COMPILE_FLAGS_APPEND=${lib.escapeShellArg "-I${rocmHome}/include"}"
        # Workaround: the HIP=1 branch leaves the nvcc-only ink/dsv4 objects unset and the
        # backend_cuda_{ink,dsv4}.o rules hardcode nvcc. Drive them through hipcc with the
        # CUDA shims, wire inkling's objects in, and disable the NVIDIA-only tensor-core
        # (cuBLASLt) paths. Mirrors upstream PR #1756; remove together with cudaShims.
        + " NVCC=${hipcc}"
        + " NVCCFLAGS=${lib.escapeShellArg "-I${cudaShims} ${offloadArchs} -O3 -fPIC -DCOLI_CUDA"}"
        + " V4_NVCCFLAGS=${lib.escapeShellArg "-O3 -std=c++20 ${offloadArchs} -DCOLI_DSV4_NO_TC -D_GNU_SOURCE -fPIC -I${cudaShims}"}"
        + " NO_TC=1";
    };

  vulkanBuild = {
    extraBuildInputs = [
      pkgs.vulkan-headers
      pkgs.vulkan-loader
      pkgs.stdenv.cc.cc.lib
    ];
    extraNativeBuildInputs = [
      pkgs.shaderc
      pkgs.autoAddDriverRunpath
    ];
    preMake = "";
    installShaders = true; # engines load .spv at runtime; upstream install omits them
    rpathExtra = "${lib.getLib pkgs.vulkan-loader}/lib"; # engines dlopen libvulkan.so.1 without linking it
    makeArgs =
      "ARCH=${archBaseline} VK=1 GLSLC=${lib.getExe pkgs.shaderc}"
      + " EXTRA_CFLAGS=${lib.escapeShellArg "-I${lib.getDev pkgs.vulkan-headers}/include"}";
  };

  cpuBuild = {
    extraBuildInputs = [ pkgs.stdenv.cc.cc.lib ]; # libgomp.so.1 in the runtime closure
    extraNativeBuildInputs = [ ];
    preMake = "";
    installShaders = false;
    rpathExtra = "";
    makeArgs = "ARCH=${archBaseline}"; # portable ISA baseline
  };

  build =
    if isDarwin then
      darwinBuild
    else if config.modules.core.gpu.acceleration == "cuda" then
      cudaBuild
    else if config.modules.core.gpu.acceleration == "rocm" then
      rocmBuild
    else if config.modules.core.gpu.acceleration == "vulkan" then
      vulkanBuild
    else
      cpuBuild;

  colibriEngines = pkgs.stdenv.mkDerivation (finalAttrs: {
    pname = "colibri-engines";
    version = config.modules.core.lib.mkUnstableVersionWithBase colibriVersion inputs.colibri;
    inherit src;

    patches = [
      # Workaround: tier defaults precede backend selection and strict V4 validation rejects launcher settings.
      # Remove when upstream selects the backend first, preserves profile precedence and tier opt-outs,
      # owns V4 cache sizing, and accepts the V4 launcher environment in strict mode.
      ../../../patches/colibri-gpu-launch-defaults.patch
      # Workaround: the DeepSeek V4 sub-Makefile does not expand a HIP_ARCH list nor
      # inherit the parent's rocWMMA exclusion.
      # Remove when Makefile.deepseek-v4 does both itself.
      ../../../patches/colibri-deepseek-v4-hip-arch.patch
      # Workaround: the HIP compatibility header lacks the pointer attribute API used by cu_xb.cu.
      # Remove when the selected source builds cu_xb.o with HIP without this patch.
      ../../../patches/colibri-hip-pointer-attributes.patch
      # Workaround: the HIP=1 branch does not define INK_CUDA_OBJ, so inkling and its tests
      # link without backend_cuda_ink.o/cu_tier.o and die on undefined cut_*/ink_cuda_* symbols.
      # Remove when Makefile's HIP=1 branch sets INK_CUDA_OBJ itself.
      ../../../patches/colibri-hip-ink-objects.patch
      # Workaround: backend_cuda_ink.cu uses host memcpy and a 32-bit __shfl_down_sync mask,
      # both invalid under hipcc. Remove when the file is HIP-safe.
      ../../../patches/colibri-hip-ink-kernel.patch
    ]
    ++ lib.optionals (pkgs.stdenv.hostPlatform.isLinux && finalAttrs.doCheck) [
      # Workaround: upstream OpenMP sizing tests depend on the host CPU quota.
      # Remove when upstream isolates the quota and fails on fixture setup errors.
      ../../../patches/colibri-openmp-cgroup-quota.patch
    ];

    nativeBuildInputs = build.extraNativeBuildInputs;
    nativeCheckInputs = [ pkgs.buildPackages.python3Minimal ];
    buildInputs = build.extraBuildInputs;
    postFixup = lib.optionalString (build.rpathExtra != "") ''
      find "$out/lib/colibri" -type f -perm -111 -exec patchelf --add-rpath ${build.rpathExtra} {} +
    '';

    # Compile independently of the Python runtime and dashboard.
    buildPhase = ''
      runHook preBuild
      ${build.preMake}
      make -C c install ${build.makeArgs} DESTDIR=$out PREFIX= BINDIR=/bin LIBEXECDIR=/lib/colibri
      ${lib.optionalString build.installShaders ''
        mkdir -p "$out/lib/colibri/shaders"
        cp c/shaders/*.spv "$out/lib/colibri/shaders/"
      ''}
      runHook postBuild
    '';

    # Workaround: test-c is only sandbox-validated on x86_64 Linux.
    # Remove when the remaining supported platforms pass their sandbox checks.
    doCheck = pkgs.stdenv.hostPlatform.isLinux && pkgs.stdenv.hostPlatform.isx86_64;
    checkPhase = ''
      runHook preCheck
      make -C c test-c ARCH=${archBaseline}
      python3 -m unittest discover -s c/tests -p test_v4_cli.py -k cuda_defaults_follow
      runHook postCheck
    '';

    dontInstall = true;

    meta = {
      description = "Run large MoE models in pure C, experts streamed from disk";
      homepage = "https://github.com/JustVugg/colibri";
      license = lib.licenses.asl20;
      platforms = lib.platforms.linux ++ lib.platforms.darwin;
    };
  });

  colibriPackage = pkgs.stdenvNoCC.mkDerivation {
    pname = "colibri";
    inherit (colibriEngines) version;
    dontUnpack = true;
    dontBuild = true;
    nativeBuildInputs = [
      pkgs.makeWrapper
      pkgs.buildPackages.lndir
    ];
    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      lndir -silent ${colibriEngines} "$out"
      # Python resolves resource paths through __file__; keep scripts in this tree.
      while IFS= read -r -d "" script; do
        source=$(readlink -f "$script")
        rm "$script"
        cp "$source" "$script"
      done < <(find "$out/lib/colibri" -type l -name '*.py' -print0)
      cp "$out/bin/coli" "$out/lib/colibri/coli"
      rm "$out/bin/coli"
      ln -s ../lib/colibri/colibri "$out/bin/glm"
      makeWrapper ${pythonEnv}/bin/python "$out/bin/coli" \
        --add-flags "$out/lib/colibri/coli" \
        --set PYTHONPATH "$out/lib/colibri:${pythonEnv}/${pkgs.python3.sitePackages}"
      runHook postInstall
    '';
    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      export PYTHONDONTWRITEBYTECODE=1
      for engine in colibri glm53 inkling kimi_k3 olmoe qwen36 qwen38 \
        deepseek_v41 mimo qwenimage laya gliner_decide colibri-tui; do
        test -x "$out/lib/colibri/$engine"
      done
      test -f "$out/lib/colibri/tools/iq3xxs_grid.json"
      test -f "$out/lib/colibri/ui/index.html"
      ${pythonEnv}/bin/python "$out/lib/colibri/ui/server.py" --help > /dev/null
      PYTHONPATH=$out/lib/colibri/ui ${pythonEnv}/bin/python - <<'PY'
      from io import BytesIO
      from docs import extract
      from pypdf import PdfWriter
      from pypdf.generic import DecodedStreamObject, DictionaryObject, NameObject

      writer = PdfWriter()
      page = writer.add_blank_page(width=200, height=200)
      font = DictionaryObject({
          NameObject("/Type"): NameObject("/Font"),
          NameObject("/Subtype"): NameObject("/Type1"),
          NameObject("/BaseFont"): NameObject("/Helvetica"),
      })
      page[NameObject("/Resources")] = DictionaryObject({
          NameObject("/Font"): DictionaryObject({NameObject("/F1"): font}),
      })
      stream = DecodedStreamObject()
      stream.set_data(b"BT /F1 12 Tf 10 50 Td (Colibri PDF extraction) Tj ET")
      page.replace_contents(stream)
      pdf = BytesIO()
      writer.write(pdf)
      assert "Colibri PDF extraction" in extract("test.pdf", pdf.getvalue())["text"]
      PY
      $out/bin/coli --version
      PYTHONPATH=$out/lib/colibri ${pythonEnv}/bin/python - "$out/lib/colibri" <<'PY'
      from pathlib import Path
      import sys
      import openai_server
      assert openai_server.HERE == Path(sys.argv[1]).resolve()
      PY
      PYTHONPATH=$out/lib/colibri/tools ${pythonEnv}/bin/python - <<'PY'
      import io
      import numpy
      from PIL import Image
      from qwen38_image import preprocess
      image = io.BytesIO()
      Image.new("RGB", (32, 32)).save(image, format="PNG")
      patches, height, width = preprocess(image.getvalue())
      assert patches.dtype == numpy.float32 and numpy.isfinite(patches).all()
      assert patches.size > 0 and height > 0 and width > 0
      PY
      runHook postInstallCheck
    '';
    passthru = {
      engines = colibriEngines;
      integrationPython = pythonEnv;
    };
    meta = colibriEngines.meta // {
      mainProgram = "coli";
    };
  };
in
{
  options.modules.development.colibri = {
    enable = lib.mkEnableOption "colibri MoE inference engine (GLM-5.2, Inkling, Kimi K3, Qwen3.6, OLMoE, DeepSeek V4 Flash)";

    package = lib.mkOption {
      type = lib.types.package;
      default = colibriPackage;
      defaultText = lib.literalExpression "colibriPackage";
      description = "colibri package (Metal on Darwin, CUDA/ROCm/Vulkan on Linux when available, otherwise CPU)";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ cfg.package ];
  };
}
