{
  pkgs,
  home-manager,
  inputs,
}:
let
  lib = pkgs.lib;
  fixtureHome = "/home/development-check";
  configureGpuWith =
    selectedInputs: gpuModule: settings:
    home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      extraSpecialArgs = {
        inputs = selectedInputs;
      };
      modules = [
        ../home-manager/modules/core/lib.nix
        gpuModule
        ../home-manager/modules/themes/default.nix
        ../home-manager/modules/development/aoe.nix
        ../home-manager/modules/development/herdr.nix
        ../home-manager/modules/development/opencode.nix
        ../home-manager/modules/development/caveman.nix
        ../home-manager/modules/development/ollama.nix
        {
          home = {
            username = "development-check";
            homeDirectory = fixtureHome;
            stateVersion = "26.05";
          };
        }
        settings
      ];
    };
  configureWith =
    selectedInputs: configureGpuWith selectedInputs ../home-manager/modules/core/gpu.nix;
  configure = configureWith inputs;

  # Shadowed host selecting Vulkan: gfx902 is not a ROCm target and /dev/kfd
  # is absent. Vulkan is this flake's path to an integrated GPU.
  vulkanGpu =
    let
      shadow = builtins // {
        getEnv =
          name:
          {
            NIX_GPU_ROCM_TARGETS = "gfx902";
          }
          .${name} or "";
        pathExists =
          path:
          let
            p = toString path;
          in
          p == "/dev/dri" || p == "/sys/module/amdgpu";
        readDir = path: if toString path == "/dev/dri" then { renderD128 = "unknown"; } else { };
      };
    in
    builtins.scopedImport { builtins = shadow; } ../home-manager/modules/core/gpu.nix;
  # Shadowed host selecting CUDA, where Ollama admits integrated GPUs by
  # default and the flag is absent.
  cudaGpu =
    let
      shadow = builtins // {
        getEnv =
          name:
          {
            NIX_GPU_NVIDIA_DRIVER_VERSION = "615.71.09";
            NIX_GPU_CUDA_PROBE_STATUS = "ok";
            NIX_GPU_CUDA_CAPABILITIES = "8.9";
          }
          .${name} or "";
        pathExists = path: toString path == "/sys/module/nvidia";
        readDir = _: { };
      };
    in
    builtins.scopedImport { builtins = shadow; } ../home-manager/modules/core/gpu.nix;
  ollamaSettings = {
    modules.core.gpu.enable = true;
    modules.development.ollama = {
      enable = true;
      enableService = true;
    };
    services.ollama.package = pkgs.hello;
  };
  ollamaOn = gpuModule: extra: (configureGpuWith inputs gpuModule (ollamaSettings // extra)).config;
  ollamaVulkanHost = ollamaOn vulkanGpu { };
  # Single key override of a profile-assigned flag, for a host preferring its
  # discrete device; Ollama reports Vulkan iGPUs as unstable on mixed
  # iGPU/dGPU systems.
  ollamaVulkanHostOptedOut = ollamaOn vulkanGpu {
    services.ollama.environmentVariables.OLLAMA_IGPU_ENABLE = lib.mkForce "0";
  };
  ollamaCudaHost = ollamaOn cudaGpu { };
  ollamaEnabled =
    (configure {
      modules.development.ollama = {
        enable = true;
        enableService = true;
      };
      services.ollama.package = pkgs.hello;
    }).config;
  ollamaCliOnly =
    (configure {
      modules.development.ollama.enable = true;
    }).config;
  ollamaLanHost =
    (configure {
      modules.development.ollama = {
        enable = true;
        enableService = true;
        host = "0.0.0.0";
      };
      services.ollama.package = pkgs.hello;
    }).config;
  # Flag Ollama requires before admitting a Vulkan integrated GPU.
  ollamaIgpuFlag = config: config.services.ollama.environmentVariables.OLLAMA_IGPU_ENABLE or null;
  # Listen address as the option and the generated user unit hold it.
  ollamaHost = config: config.services.ollama.host;
  ollamaUnitEnv = config: config.systemd.user.services.ollama.Service.Environment or [ ];
  ollamaDisabled =
    (configure {
      modules.development.ollama.enable = false;
      services.ollama.package = pkgs.hello;
    }).config;
  seeded =
    (configure {
      modules.development = {
        herdr = {
          enable = true;
          package = pkgs.hello;
          theme = "nord";
        };
      };
    }).config;
  aoeSeeded =
    (configure {
      home.homeDirectory = lib.mkForce "${fixtureHome}/aoe literal $missing ' $(touch aoe-shell-expanded)";
      # This option does not export XDG_CONFIG_HOME when XDG management is disabled.
      xdg.enable = false;
      xdg.configHome = "${fixtureHome}/not-exported-config-home";
      modules.development.aoe = {
        enable = true;
        package = pkgs.hello;
        theme = "dracula";
        defaultTool = "codex";
      };
    }).config;
  aoeManaged =
    (configure {
      home.homeDirectory = lib.mkForce "${fixtureHome}/managed home";
      xdg = {
        enable = true;
        configHome = "${fixtureHome}/managed XDG config";
      };
      modules.development.aoe = {
        enable = true;
        package = pkgs.hello;
        theme = "dracula";
        defaultTool = "freebuff";
      };
    }).config;
  desktop =
    settings:
    (configure {
      modules.development.opencode = {
        enable = true;
        enableDesktop = true;
      }
      // settings;
    }).config;
  opencodePackages = (desktop { }).modules.development.opencode;
  opencodeInputPackages = inputs.opencode.packages.${pkgs.stdenv.hostPlatform.system};
  explicitCli = opencodeInputPackages.default;
  explicitDesktop = (desktop { opencodePackage = explicitCli; }).modules.development.opencode;
  desktopBundlesCli =
    package: cli:
    builtins.hasAttr (builtins.unsafeDiscardStringContext cli.drvPath) (
      builtins.getContext package.postInstall
    );
  opencodeEditorLock =
    pkgs.runCommand "check-opencode-editor-lock"
      {
        __darwinAllowLocalNetworking = pkgs.stdenv.hostPlatform.isDarwin;
        nativeBuildInputs = [
          pkgs.bun
          pkgs.curl
          pkgs.neovim-unwrapped
          pkgs.patch
        ];
      }
      ''
        mkdir -p packages/tui packages/cli/src/commands/handlers packages/cli/src/services packages/server/src/handlers packages/client/src/{solid,effect} packages/core/{src/session,test}
        cp -R ${inputs.opencode}/packages/tui/src packages/tui/
        cp ${inputs.opencode}/packages/cli/src/commands/handlers/default.ts packages/cli/src/commands/handlers/
        cp ${inputs.opencode}/packages/server/src/routes.ts packages/server/src/
        cp ${inputs.opencode}/packages/server/src/handlers/session.ts packages/server/src/handlers/
        cp ${inputs.opencode}/packages/client/src/solid/connection.ts packages/client/src/solid/
        cp ${inputs.opencode}/packages/client/src/effect/service.ts packages/client/src/effect/
        cp ${inputs.opencode}/packages/cli/src/services/server-connection.ts packages/cli/src/services/
        cp ${inputs.opencode}/packages/core/src/session/{error,execution,inbox,move,session}.ts packages/core/src/session/
        cp ${inputs.opencode}/packages/core/src/session.ts packages/core/src/
        cp ${inputs.opencode}/packages/core/test/session-runner.test.ts packages/core/test/
        chmod -R u+w packages/tui/src packages/cli/src packages/server/src packages/client/src packages/core
        patch -p1 --fuzz=0 < ${../patches/opencode-neovim-editor-lock.patch}
        cp -R ${inputs.opencode-nvim} opencode-nvim
        chmod -R u+w opencode-nvim
        patch -d opencode-nvim -p1 --fuzz=0 < ${../patches/opencode-nvim-managed-routing.patch}
        cp ${./opencode-nvim-managed-routing.lua} neovim-routing.lua
        cp ${./opencode-editor-lock.ts} regression.ts
        bun ./regression.ts
        touch "$out"
      '';
  opencodeStages =
    let
      src = "${inputs.opencode}/packages/desktop";
      libc =
        lib.findFirst (package: package.name == "libc") null
          (builtins.fromTOML (builtins.readFile "${src}/Cargo.lock")).package;
      libcSrc = pkgs.fetchurl {
        url = "https://static.crates.io/crates/libc/libc-${libc.version}.crate";
        sha256 = libc.checksum;
      };
    in
    pkgs.runCommandCC "check-opencode-stages"
      {
        nativeBuildInputs = [
          pkgs.cargo
          pkgs.patch
          pkgs.rustc
        ];
      }
      ''
        sidecar=apps/desktop/src/workspace/servers/sidecar
        mkdir -p "$sidecar" regression/src libc
        cp ${src}/"$sidecar/cli.rs" "$sidecar/"
        chmod u+w "$sidecar/cli.rs"
        ${lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
          patch -p1 --fuzz=0 < ${../patches/opencode-nix-cli-stages.patch}
        ''}

        # Compile the actual cleanup code and its helpers without the rest of Desktop.
        sed -n \
          -e '/^fn current_arch(/,/^}/p' \
          -e '/^pub(super) fn stage_name(/,/^}/p' \
          -e '/^enum AdoptedKeep {/,/^\/\/\/ Spawns/{ /^\/\/\/ Spawns/!p; }' \
          -e '/^pub(super) fn clean_stages(/,/^}/p' \
          "$sidecar/cli.rs" > regression/src/stages.rs
        cp ${src}/"$sidecar/staging.rs" regression/src/
        sed -n '/^pub(super) fn is_alive(/,/^}/p' \
          ${src}/"$sidecar/process.rs" > regression/src/process_alive.rs
        cp ${./opencode-stages.rs} regression/src/main.rs

        # libc is the only external dependency of these source files.
        tar -xf ${libcSrc} -C libc --strip-components=1
        cat > regression/Cargo.toml <<'TOML'
        [package]
        name = "opencode-stages"
        version = "0.0.0"
        edition = "2024"

        [dependencies]
        libc = { path = "../libc" }
        TOML
        export CARGO_HOME="$TMPDIR/cargo-home"
        fixture="$TMPDIR/opencode-stage-fixture"
        mkdir -p "$fixture/exact-stage"
        OPENCODE_NIX_STORE_DIR="$fixture" cargo build --offline --manifest-path regression/Cargo.toml
        cp regression/target/debug/opencode-stages "$fixture/exact-stage/opencode-cli"
        "$fixture/exact-stage/opencode-cli" "$TMPDIR"
        touch "$out"
      '';
  alternateChannelCli = opencodePackages.opencodePackage.overrideAttrs (previousAttrs: {
    env = previousAttrs.env // {
      OPENCODE_CHANNEL = "latest";
    };
  });
  mismatchedDesktop =
    (desktop {
      opencodePackage = alternateChannelCli;
    }).modules.development.opencode.desktopPackage;
  overridden = desktop {
    opencodePackage = alternateChannelCli;
    desktopPackage = pkgs.hello;
  };
  optedOut = desktop { desktopPackage = null; };
  disabled = desktop { enableDesktop = false; };
  neovimCliFor =
    opencodePackage:
    (desktop {
      inherit opencodePackage;
      enableDesktop = false;
    }).modules.development.opencode.neovimPackage;
  neovimChannelFor = opencodePackage: (neovimCliFor opencodePackage).env.OPENCODE_CHANNEL;
  opencodeNeovimPackage =
    pkgs.runCommand "check-opencode-neovim-package"
      {
        __darwinAllowLocalNetworking = pkgs.stdenv.hostPlatform.isDarwin;
        nativeBuildInputs = [
          pkgs.bun
          pkgs.curl
          pkgs.neovim-unwrapped
          pkgs.patch
        ];
      }
      ''
        cp -R ${inputs.opencode-nvim} opencode-nvim
        chmod -R u+w opencode-nvim
        patch -d opencode-nvim -p1 --fuzz=0 < ${../patches/opencode-nvim-managed-routing.patch}
        bun ${./opencode-neovim-package.ts} ${lib.getExe (neovimCliFor null)} "$PWD/opencode-nvim"
        touch "$out"
      '';
  privateChannel = "neovim-${opencodePackages.neovimPackage.env.OPENCODE_VERSION}";
  differentVersionCli = opencodePackages.opencodePackage.overrideAttrs (previousAttrs: {
    env = previousAttrs.env // {
      OPENCODE_VERSION = "0.0.0-consumer-check";
    };
  });
  scripts = pkgs.writeText "development-activation-fixtures.json" (
    builtins.toJSON {
      inherit fixtureHome;
      runHelper = "${home-manager}/lib/bash/home-manager.sh";
      caveman =
        map
          (
            suffix:
            let
              config =
                (configure {
                  home.homeDirectory = lib.mkForce "${fixtureHome}/caveman/${suffix}";
                  modules.development.caveman = {
                    enable = true;
                    package = pkgs.hello;
                  };
                }).config;
            in
            {
              homeDirectory = config.home.homeDirectory;
              profileDirectory = config.home.profileDirectory;
              script = config.home.activation.cavemanBlocksProfile.data;
            }
          )
          [
            "plain"
            "$missing"
            "quote ' path"
            "$(touch caveman-shell-expanded)"
          ];
      aoe = {
        script = aoeSeeded.home.activation.aoeConfig.data;
        homeDirectory = aoeSeeded.home.homeDirectory;
        isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
      };
      aoeManaged = {
        script = aoeManaged.home.activation.aoeConfig.data;
        homeDirectory = aoeManaged.home.homeDirectory;
        configHome = aoeManaged.xdg.configHome;
      };
      aoeExports =
        map
          (
            value:
            let
              configured =
                (configure {
                  home.homeDirectory = lib.mkForce "${fixtureHome}/export home";
                  home.sessionVariables.XDG_CONFIG_HOME = value;
                  xdg.enable = false;
                  modules.development.aoe = {
                    enable = true;
                    package = pkgs.hello;
                    defaultTool = "codex";
                  };
                }).config;
            in
            {
              inherit value;
              script = configured.home.activation.aoeConfig.data;
              homeDirectory = configured.home.homeDirectory;
            }
          )
          [
            null
            "$HOME/expanded config"
          ];
      herdr = {
        script = seeded.home.activation.herdrConfig.data;
        directory = ".config/herdr";
      };
    }
  );
in
assert !(builtins.tryEval mismatchedDesktop).success;
assert
  overridden.modules.development.opencode.opencodePackage.outPath == alternateChannelCli.outPath;
assert overridden.modules.development.opencode.desktopPackage == pkgs.hello;
assert builtins.elem pkgs.hello overridden.home.packages;
assert optedOut.modules.development.opencode.desktopPackage == null;
assert map toString optedOut.home.packages == map toString disabled.home.packages;
assert opencodePackages.neovimPackage.outPath == opencodePackages.opencodePackage.outPath;
assert explicitDesktop.opencodePackage.outPath == explicitCli.outPath;
assert explicitCli.outPath == opencodeInputPackages.opencode.outPath;
assert explicitCli.node_modules.outPath == opencodePackages.opencodePackage.node_modules.outPath;
assert explicitCli.node_modules.outPath == explicitDesktop.neovimPackage.node_modules.outPath;
assert desktopBundlesCli opencodePackages.desktopPackage opencodePackages.opencodePackage;
assert desktopBundlesCli explicitDesktop.desktopPackage explicitCli;
assert desktopBundlesCli opencodeInputPackages.opencode-desktop explicitCli;
assert explicitDesktop.neovimPackage.env.OPENCODE_CHANNEL == privateChannel;
assert neovimChannelFor alternateChannelCli == privateChannel;
assert neovimChannelFor differentVersionCli == privateChannel;
assert neovimChannelFor pkgs.hello == privateChannel;
assert (neovimCliFor pkgs.hello).outPath == (neovimCliFor null).outPath;
assert
  if pkgs.stdenv.hostPlatform.isLinux then
    ollamaVulkanHost.modules.core.gpu.acceleration == "vulkan"
    && ollamaVulkanHost.modules.core.gpu.rocmTargets == [ ]
    && ollamaIgpuFlag ollamaVulkanHost == "1"
    && ollamaIgpuFlag ollamaVulkanHostOptedOut == "0"
    && ollamaCudaHost.modules.core.gpu.acceleration == "cuda"
    && ollamaIgpuFlag ollamaCudaHost == null
  else
    true;
assert
  ollamaEnabled.modules.core.gpu.acceleration == "default" && ollamaIgpuFlag ollamaEnabled == null;
assert
  if pkgs.stdenv.hostPlatform.isLinux then
    ollamaHost ollamaEnabled == "127.0.0.1" && ollamaHost ollamaLanHost == "0.0.0.0"
  else
    true;
assert
  if pkgs.stdenv.hostPlatform.isLinux then
    builtins.elem "OLLAMA_HOST=127.0.0.1:11434" (ollamaUnitEnv ollamaEnabled)
    && builtins.elem "OLLAMA_HOST=0.0.0.0:11434" (ollamaUnitEnv ollamaLanHost)
  else
    true;
assert !(ollamaDisabled.systemd.user.services ? ollama);
assert !(ollamaDisabled.launchd.agents ? ollama);
assert !(ollamaDisabled.home.file ? ".Brewfile");
assert !(builtins.elem pkgs.hello ollamaDisabled.home.packages);
assert !(ollamaCliOnly.systemd.user.services ? ollama);
assert !(ollamaCliOnly.launchd.agents ? ollama);
assert
  if pkgs.stdenv.hostPlatform.isLinux then
    ollamaEnabled.xdg.configFile ? "systemd/user/ollama.service"
    && lib.count (package: package == pkgs.hello) ollamaEnabled.home.packages == 1
    && lib.count (package: package == pkgs.ollama) ollamaCliOnly.home.packages == 1
  else
    !(ollamaEnabled.systemd.user.services ? ollama)
    && !(ollamaEnabled.launchd.agents ? ollama)
    && !(builtins.elem pkgs.hello ollamaEnabled.home.packages)
    && ollamaEnabled.home.file ? ".Brewfile";
pkgs.runCommand "check-development-integrations"
  {
    nativeBuildInputs = [ pkgs.python3 ];
    buildInputs = [
      opencodeEditorLock
      opencodeStages
    ]
    ++ lib.optional pkgs.stdenv.hostPlatform.isLinux opencodeNeovimPackage;
    passthru.tests = {
      opencode-editor-lock = opencodeEditorLock;
      opencode-neovim-package = opencodeNeovimPackage;
      opencode-stages = opencodeStages;
      opencode-desktop =
        let
          cli = opencodePackages.opencodePackage;
          package = opencodePackages.desktopPackage;
          resources =
            if pkgs.stdenv.hostPlatform.isDarwin then
              "${package}/Applications/OpenCode.app/Contents/Resources"
            else
              "${package}/share/opencode";
        in
        pkgs.runCommand "check-opencode-desktop-bundle" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          export HOME="$TMPDIR/home"
          export XDG_CONFIG_HOME="$HOME/.config"
          export XDG_DATA_HOME="$HOME/.local/share"
          export XDG_STATE_HOME="$HOME/.local/state"
          export XDG_CACHE_HOME="$HOME/.cache"
          mkdir -p "$HOME"
          python3 - ${lib.getExe cli} ${resources}/opencode-cli ${lib.escapeShellArg cli.version} <<'PY'
          from pathlib import Path
          import shutil
          import subprocess
          import sys
          import tempfile

          selected, bundled, expected = sys.argv[1:]
          manifest = Path(bundled).with_name("opencode-cli.version")
          assert manifest.read_text().strip() == expected, manifest.read_text()

          def version(executable):
              return subprocess.check_output([executable, "--version"], text=True, timeout=30).strip()

          selected_version = version(selected)
          assert expected in selected_version, selected_version
          assert version(bundled) == selected_version, "Desktop bundled a different CLI version"
          with tempfile.TemporaryDirectory() as directory:
              staged = Path(directory) / "opencode"
              shutil.copy2(bundled, staged)
              assert version(staged) == selected_version, "Desktop's staged CLI cannot run independently"
          print("opencode: bundled CLI, version manifest and copied runtime agree")
          PY
          touch "$out"
        '';
    };
  }
  ''
    python3 - ${scripts} <<'PY'
    import json
    import os
    from pathlib import Path
    import shlex
    import stat
    import subprocess
    import sys
    import tempfile
    import tomllib

    metadata = json.loads(Path(sys.argv[1]).read_text())

    def activate(script, environment, *, cwd=None, dry=False):
        result = subprocess.run(
            ["${lib.getExe pkgs.bash}", "--noprofile", "--norc", "-euc", script],
            env={**environment, **({"DRY_RUN": "1"} if dry else {})},
            cwd=cwd, capture_output=True, text=True, timeout=10,
        )
        assert result.returncode == 0, (cwd or environment["HOME"], dry, result.stdout, result.stderr)

    with tempfile.TemporaryDirectory(prefix="development-check-") as temporary:
        root = Path(temporary)
        for name in ("herdr",):
            fixture = metadata[name]
            for initial in ("absent", "directory", "user-file", "empty-file"):
                home = root / name / initial / "home with spaces"
                home.mkdir(parents=True)
                directory = home / fixture["directory"]
                target = directory / "config.toml"
                if initial != "absent":
                    directory.mkdir(parents=True)
                user_bytes = b"# user-owned configuration\n"
                if initial in ("user-file", "empty-file"):
                    target.write_bytes(user_bytes if initial == "user-file" else b"")
                    target.chmod(0o600)
                before = target.read_bytes() if target.exists() else None
                script = (
                    "umask 027\nsource " + shlex.quote(metadata["runHelper"]) + "\n"
                    + fixture["script"].replace(metadata["fixtureHome"], str(home))
                )
                environment = {
                    "HOME": str(home),
                    "PATH": "${lib.makeBinPath [ pkgs.coreutils ]}",
                    "NO_COLOR": "1",
                }
                activate(script, environment, dry=True)
                assert directory.exists() == (initial != "absent"), (name, initial)
                assert target.exists() == (before is not None), (name, initial)
                if before is not None:
                    assert target.read_bytes() == before
                    assert stat.S_IMODE(target.stat().st_mode) == 0o600
                activate(script, environment)
                if before is None:
                    tomllib.loads(target.read_text())
                    assert stat.S_IMODE(target.stat().st_mode) == 0o640
                    target.write_bytes(user_bytes)
                    target.chmod(0o600)
                    before = user_bytes
                activate(script, environment, dry=True)
                activate(script, environment)
                assert target.read_bytes() == before, (name, initial)
                assert stat.S_IMODE(target.stat().st_mode) == 0o600
                print(f"{name}: {initial}: dry-run, seed and user edits preserved")

        fixture = metadata["aoe"]
        # These cases follow AoE's consumer contract in src/session/mod.rs:
        # Linux always uses XDG; Darwin prefers existing XDG, then legacy,
        # then an absolute XDG environment opt-in, then its legacy default.
        for variable in ("unset", "empty", "relative", "absolute"):
            for layout in ("fresh", "xdg", "legacy", "both"):
                for initial in ("absent", "user-file", "empty-file", "dangling-symlink"):
                    case = (variable, layout, initial)
                    case_root = root / "aoe" / variable / layout / initial
                    home = Path(fixture["homeDirectory"].replace(metadata["fixtureHome"], str(case_root)))
                    home.mkdir(parents=True)
                    environment = {
                        "HOME": str(home),
                        "PATH": "${lib.makeBinPath [ pkgs.coreutils ]}",
                        "NO_COLOR": "1",
                    }
                    if variable != "unset":
                        environment["XDG_CONFIG_HOME"] = {
                            "empty": "",
                            "relative": "relative config",
                            "absolute": str(case_root / "XDG literal $missing ' $(touch aoe-shell-expanded)"),
                        }[variable]
                    env_xdg = environment.get("XDG_CONFIG_HOME", "")
                    absolute_env = env_xdg.startswith("/")
                    xdg = (Path(env_xdg) if absolute_env else home / ".config") / "agent-of-empires"
                    legacy = home / ".agent-of-empires"
                    if layout in ("xdg", "both"):
                        xdg.mkdir(parents=True)
                    if layout in ("legacy", "both"):
                        legacy.mkdir(parents=True)
                    if not fixture["isDarwin"] or layout in ("xdg", "both"):
                        directory = xdg
                    elif layout == "legacy" or not absolute_env:
                        directory = legacy
                    else:
                        directory = xdg
                    target = directory / "config.toml"
                    user_bytes = b"# user-owned configuration\n"
                    if initial != "absent":
                        directory.mkdir(parents=True, exist_ok=True)
                        if initial == "dangling-symlink":
                            target.symlink_to("missing-user-config")
                        else:
                            target.write_bytes(user_bytes if initial == "user-file" else b"")
                            target.chmod(0o600)
                    # The nonselected layout may contain a different user's config.
                    other = legacy if directory == xdg else xdg
                    other_target = other / "config.toml"
                    if other.exists():
                        other_target.write_bytes(b"# other layout remains untouched\n")
                        other_target.chmod(0o600)
                    before_paths = set(case_root.rglob("*"))
                    before_files = {
                        file: (file.read_bytes(), stat.S_IMODE(file.stat().st_mode))
                        for file in before_paths if file.is_file()
                    }
                    script = (
                        "umask 027\nsource " + shlex.quote(metadata["runHelper"]) + "\n"
                        + fixture["script"].replace(metadata["fixtureHome"], str(case_root))
                    )
                    def activate_aoe(dry=False):
                        activate(script, environment, cwd=case_root, dry=dry)
                        assert not (case_root / "aoe-shell-expanded").exists(), case

                    activate_aoe(dry=True)
                    assert set(case_root.rglob("*")) == before_paths, case
                    activate_aoe()
                    if initial == "absent":
                        seeded_config = tomllib.loads(target.read_text())
                        assert seeded_config["theme"]["name"] == "dracula", case
                        assert seeded_config["session"]["default_tool"] == "codex", case
                        assert stat.S_IMODE(target.stat().st_mode) == 0o640, case
                        target.write_bytes(user_bytes)
                        target.chmod(0o600)
                        before_files[target] = (user_bytes, 0o600)
                    activate_aoe(dry=True)
                    activate_aoe()
                    for file, (content, mode) in before_files.items():
                        assert file.read_bytes() == content, (case, file)
                        assert stat.S_IMODE(file.stat().st_mode) == mode, (case, file)
                    if initial == "dangling-symlink":
                        assert target.is_symlink() and os.readlink(target) == "missing-user-config", case
                        assert not target.exists(), case
                    assert not (case_root / "not-exported-config-home").exists(), case
                    assert other.exists() == (other in before_paths), case
                    assert not (case_root / "relative config").exists(), case
                    print(f"aoe: {case}: consumer path, dry-run and user data preserved")

        # A switch must seed the future managed environment, not an absent or stale export.
        for ambient in ("unset", "old"):
            fixture = metadata["aoeManaged"]
            case_root = root / "aoe-managed" / ambient
            home = Path(fixture["homeDirectory"].replace(metadata["fixtureHome"], str(case_root)))
            home.mkdir(parents=True)
            config_home = Path(fixture["configHome"].replace(metadata["fixtureHome"], str(case_root)))
            old = home / "previous-config"
            environment = {"HOME": str(home), "PATH": "${
              lib.makeBinPath [ pkgs.coreutils ]
            }", "NO_COLOR": "1"}
            if ambient == "old":
                environment["XDG_CONFIG_HOME"] = str(old)
            script = ("source " + shlex.quote(metadata["runHelper"]) + "\n"
                      + fixture["script"].replace(metadata["fixtureHome"], str(case_root)))
            for dry in (True, False):
                activate(script, environment, cwd=case_root, dry=dry)
                target = config_home / "agent-of-empires/config.toml"
                assert target.exists() != dry, (ambient, dry)
            seeded_config = tomllib.loads(target.read_text())
            assert seeded_config["theme"]["name"] == "dracula", ambient
            assert seeded_config["session"]["default_tool"] == "freebuff", ambient
            assert not (home / ".config/agent-of-empires").exists(), ambient
            assert not old.exists(), ambient
            print(f"aoe: managed XDG with {ambient} ambient export selects future consumer path")

        # Use the same null filtering and POSIX expansion as the future HM session.
        for fixture in metadata["aoeExports"]:
            case = "null" if fixture["value"] is None else "expanded"
            case_root = root / "aoe-export" / case
            home = Path(fixture["homeDirectory"].replace(metadata["fixtureHome"], str(case_root)))
            home.mkdir(parents=True)
            inherited = home / "ambient config"
            environment = {"HOME": str(home), "XDG_CONFIG_HOME": str(inherited),
                           "PATH": "${lib.makeBinPath [ pkgs.coreutils ]}", "NO_COLOR": "1"}
            script = ("source " + shlex.quote(metadata["runHelper"]) + "\n"
                      + fixture["script"].replace(metadata["fixtureHome"], str(case_root)))
            activate(script, environment, cwd=case_root)
            expected = inherited if case == "null" else home / "expanded config"
            assert tomllib.loads((expected / "agent-of-empires/config.toml").read_text())["session"]["default_tool"] == "codex"
            assert not (home / ".config/agent-of-empires").exists(), case
            if case == "expanded":
                assert not inherited.exists(), case
            print(f"aoe: {case} session export matches Home Manager shell semantics")

        # Relocate only the safe prefix; retain Nix's quoting of literal paths.
        for fixture in metadata["caveman"]:
            home = Path(fixture["homeDirectory"].replace(metadata["fixtureHome"], str(root)))
            profile = Path(fixture["profileDirectory"].replace(metadata["fixtureHome"], str(root)))
            redirect = root / "redirect" / home.name
            home.mkdir(parents=True)
            redirect.mkdir(parents=True)
            relative = Path(".local/share/caveman-blocks/bin/caveman-blocks")
            legacy = "${builtins.storeDir}/00000000000000000000000000000000-caveman-blocks-0.1.0/bin/caveman-blocks"
            hooks = [home / relative, redirect / relative]
            for hook in hooks:
                hook.parent.mkdir(parents=True)
                hook.symlink_to(legacy)
            original_inodes = [(hook.lstat().st_dev, hook.lstat().st_ino) for hook in hooks]
            binary = profile / "bin/caveman-blocks"
            binary.parent.mkdir(parents=True)
            binary.write_text("#!${lib.getExe pkgs.bash}\nexit 0\n")
            binary.chmod(0o755)
            binary_inode = (binary.stat().st_dev, binary.stat().st_ino)
            script = (
                "source " + shlex.quote(metadata["runHelper"]) + "\n"
                + fixture["script"].replace(metadata["fixtureHome"], str(root))
                + '\n[[ "$CDPATH" == "$EXPECTED_CDPATH" ]]\n'
            )
            environment = {
                "HOME": str(home),
                "PATH": "${lib.makeBinPath [ pkgs.coreutils ]}",
                "NO_COLOR": "1",
                "VERBOSE": "1",
                "CDPATH": str(redirect) + ":.",
                "EXPECTED_CDPATH": str(redirect) + ":.",
            }
            def migrate(dry=False):
                pending = os.readlink(hooks[0]) == legacy
                result = subprocess.run(
                    ["${lib.getExe pkgs.bash}", "--noprofile", "--norc", "-euc", script],
                    env={**environment, **({"DRY_RUN": "1"} if dry else {})},
                    cwd=root, capture_output=True, text=True, timeout=10,
                )
                assert result.returncode == 0, (home.name, dry, result.stdout, result.stderr)
                if pending:
                    assert f"caveman: migrating existing Blocks hook to {binary}" in result.stdout
                assert not (hooks[0].parent / "caveman-shell-expanded").exists()
                assert (binary.stat().st_dev, binary.stat().st_ino) == binary_inode

            migrate(dry=True)
            assert [os.readlink(hook) for hook in hooks] == [legacy, legacy]
            assert [(hook.lstat().st_dev, hook.lstat().st_ino) for hook in hooks] == original_inodes
            migrate()
            assert os.readlink(hooks[0]) == str(binary)
            assert os.readlink(hooks[1]) == legacy
            assert (hooks[1].lstat().st_dev, hooks[1].lstat().st_ino) == original_inodes[1]
            migrated_inode = (hooks[0].lstat().st_dev, hooks[0].lstat().st_ino)
            migrate(dry=True)
            migrate()
            assert os.readlink(hooks[0]) == str(binary)
            assert (hooks[0].lstat().st_dev, hooks[0].lstat().st_ino) == migrated_inode
            assert os.readlink(hooks[1]) == legacy
            assert (hooks[1].lstat().st_dev, hooks[1].lstat().st_ino) == original_inodes[1]
            print(f"caveman: {home.name}: literal profile, CDPATH isolated; dry-run and repeat preserve outside hook")
    PY
    touch "$out"
  ''
