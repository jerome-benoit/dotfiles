{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.modules.development.primeAgent;
  hp = pkgs.stdenv.hostPlatform;
  pins =
    (import ./pins {
      inherit lib;
      inherit (pkgs) fetchurl fetchzip;
    }).primeAgent;

  platforms = [
    "aarch64-darwin"
    "aarch64-linux"
    "x86_64-linux"
  ];

  version = pins.version;
  src = pins.src;

  # beautifulsoup4's Sphinx hook requires Python >=3.12.
  # Isolate test fixes in Prime's Python package set.
  py = pkgs.python312.override (previousArgs: {
    self = py;
    packageOverrides = lib.composeExtensions (previousArgs.packageOverrides or (_: _: { })) (
      _: pythonPrev: {
        # Workaround: real-time Trio cancellation tests expire during HTTP/2 initialization on loaded builders.
        # Remove when the nixpkgs httpcore2 source checks use the virtual clock from httpx2#1231.
        httpcore2 = pythonPrev.httpcore2.overridePythonAttrs (previousAttrs: {
          patches = (previousAttrs.patches or [ ]) ++ [
            (pkgs.fetchurl {
              url = "https://github.com/pydantic/httpx2/commit/fc32b34daa5e070917979ae36b8dd91913897379.patch";
              hash = "sha256-3dG2g6WOL/xCXpXr4vz3Wz4sfS1vzeqGV29LGzrnelA=";
            })
          ];
        });
      }
    );
  });
  runtimeRoot = "${src}/prime-agent-runtime";
  runtimeProject = "${runtimeRoot}/pyproject.toml";
  runtimeLock = "${runtimeRoot}/uv.lock";

  # Pin the MCP stack to the runtime lock rather than nixpkgs package versions.
  mkLockedWheel =
    name: dependencies: pythonImportsCheck:
    py.pkgs.buildPythonPackage {
      pname = name;
      inherit (pins.python.${name}) version src;
      format = "wheel";
      inherit dependencies pythonImportsCheck;
      doCheck = false;
    };
  httpcore2 =
    mkLockedWheel "httpcore2"
      [
        py.pkgs.h11
        py.pkgs.truststore
      ]
      [ "httpcore2" ];
  httpx2 =
    mkLockedWheel "httpx2"
      [
        py.pkgs.anyio
        httpcore2
        py.pkgs.idna
        py.pkgs.truststore
        py.pkgs.typing-extensions
      ]
      [ "httpx2" ];
  mcpTypes =
    mkLockedWheel "mcp-types"
      [
        py.pkgs.pydantic
        py.pkgs.typing-extensions
      ]
      [ ];
  opentelemetryApi =
    mkLockedWheel "opentelemetry-api"
      [ py.pkgs.typing-extensions ]
      [ "opentelemetry.trace" ];
  mcp2 =
    mkLockedWheel "mcp"
      [
        py.pkgs.anyio
        httpx2
        py.pkgs.jsonschema
        mcpTypes
        opentelemetryApi
        py.pkgs.pydantic
        py.pkgs.pyjwt
        py.pkgs.cryptography
        py.pkgs.python-multipart
        py.pkgs.sse-starlette
        py.pkgs.starlette
        py.pkgs.typing-extensions
        py.pkgs.typing-inspection
        py.pkgs.uvicorn
      ]
      [ "mcp" ];
  pythonRuntimePackages = {
    inherit httpcore2 httpx2;
    mcp = mcp2;
    mcp-types = mcpTypes;
    opentelemetry-api = opentelemetryApi;
  };

  # Workaround: tyro's completion tests flake on aarch64-darwin.
  # Remove when its source build checks are reliable there.
  tyro = py.pkgs.tyro.overridePythonAttrs (previousAttrs: {
    doCheck = !pkgs.stdenv.hostPlatform.isDarwin;
    # Workaround: tyro's completion tests need compgen from the Nix build shell.
    # Remove when the nixpkgs recipe provides a shell with compgen.
    nativeCheckInputs = (previousAttrs.nativeCheckInputs or [ ]) ++ [ pkgs.bashInteractive ];
  });
  scipy = py.pkgs.scipy;

  rlm = py.pkgs.buildPythonPackage {
    pname = "prime-agent-runtime";
    version = "0.1.0";
    pyproject = true;
    src = runtimeRoot;
    build-system = [ py.pkgs.hatchling ];
    dependencies = [
      mcp2
      opentelemetryApi
      py.pkgs.pyjwt
      tyro
    ];
    doCheck = false;
  };
  runtimePackage = rlm;
  # PRIME_AGENT_KERNEL_PYTHON bypasses provisioning; supply the runtime and promised packages.
  # Keep the default package set and snapshot requirement aligned with upstream.
  kernelRequirements =
    let
      ps = py.pkgs;
      rlmPackages = import ./pins/rlm-packages.nix { inherit ps scipy tyro; };
    in
    assert builtins.attrNames rlmPackages == pins.rlmExtraPackages;
    rlmPackages
    // {
      inherit rlm;
      "${pins.snapshotRequirement}" = ps.${pins.snapshotRequirement};
    };
  bundledSkills =
    lib.mapAttrs
      (
        name: spec:
        py.pkgs.buildPythonPackage {
          pname = spec.pname or name;
          version = "0.1.0";
          pyproject = true;
          src = "${src}/skills/${name}";
          build-system = [ py.pkgs.hatchling ];
          dependencies = [ rlm ] ++ (spec.dependencies or [ ]);
          pythonImportsCheck = [ spec.importName ];
          doCheck = false;
        }
      )
      {
        agent-message.importName = "agent_message";
        agent-observe.importName = "agent_observe";
        attach-image = {
          pname = "prime-agent-skill-attach-image";
          importName = "attach_image";
          dependencies = [ py.pkgs.pillow ];
        };
        attach-video = {
          pname = "prime-agent-skill-attach-video";
          importName = "attach_video";
        };
        compact.importName = "compact";
        edit.importName = "edit";
        goal.importName = "goal";
        refine.importName = "refine";
        rlm-heartbeat.importName = "rlm_heartbeat";
        websearch = {
          pname = "prime-agent-skill-websearch";
          importName = "websearch";
          dependencies = [ py.pkgs.httpx ];
        };
      };
  kernelPython = py.withPackages (
    _ps: builtins.attrValues kernelRequirements ++ builtins.attrValues bundledSkills
  );

  supported = builtins.elem hp.system platforms;

  nativePackage =
    if !supported then
      null
    else
      pkgs.rustPlatform.buildRustPackage {
        pname = "prime-agent";
        inherit version src;
        inherit (pins) cargoHash;
        cargoDepsName = "prime-agent";
        patches = [
          # Workaround: installer-funnel and TUI updates ignore Nix ownership.
          # Remove when every managed update entry refuses before side effects.
          ../../../patches/prime-agent-nix-self-update.patch
          # Workaround: release checks treat PI_OFFLINE=0 as offline (Discussion #3735).
          # Remove when release checks share the catalog boolean parser.
          ../../../patches/prime-agent-release-offline.patch
          # Workaround: Darwin's /bin/ps probe can fail in the Nix sandbox.
          # Remove when upstream skips comparisons without process ground truth.
          ../../../patches/prime-agent-darwin-tests.patch
          # Workaround: compatible daemons can keep running a previous Nix executable.
          # Remove when upstream checks executable identity without stopping existing work.
          ../../../patches/prime-agent-nix-daemon-generation.patch
          # Workaround: login guidance references documents absent from release sources.
          # Remove when upstream points to documentation included in its releases.
          ../../../patches/prime-agent-bundled-docs.patch
          # Workaround: name-only imports can bypass the selected non-project skill source.
          # Remove when upstream binds imports to resolved skill packages.
          ../../../patches/prime-agent-python-skill-source.patch
          # Workaround: background-cell completions drop supported videos (Discussion #4363).
          # Remove when upstream preserves media through completion and provider conversion.
          ../../../patches/prime-agent-background-cell-media.patch
        ];
        PRIME_AGENT_NIX_MANAGED = "1";
        # Upstream tests exercise installer-owned builds; installCheck and
        # runtime smoke checks exercise this build's immutable Nix ownership.
        preCheck = ''
          unset PRIME_AGENT_NIX_MANAGED
          export NO_COLOR=1
        '';
        cargoBuildFlags = [
          "-p"
          "pa-cli"
        ];
        cargoTestFlags = [
          "-p"
          "pa-cli"
          "-p"
          "pa-types"
          "--lib"
        ];
        # Workaround: this wall-clock test flakes under sandbox load.
        # Remove when upstream tests idle-window reset without wall-clock producer scheduling.
        checkFlags = [
          "--skip=piped_stdin::tests::a_live_producer_resets_the_window"
        ];
        strictDeps = true;
        __darwinAllowLocalNetworking = true;

        postInstall = ''
          mkdir -p $out/share/prime-agent
          cp -r prime-agent-runtime docs skills README.md LICENSE CHANGELOG.md $out/share/prime-agent/
        '';

        meta = {
          description = "Prime Agent: self-improving RLM coding and research agent";
          homepage = "https://github.com/PrimeIntellect-ai/prime-agent";
          license = lib.licenses.mit;
          mainProgram = "prime-agent";
          inherit platforms;
        };
      };

  primeAgentPackage =
    if !supported then
      null
    else
      pkgs.stdenv.mkDerivation {
        pname = "prime-agent";
        inherit version;
        dontUnpack = true;
        dontBuild = true;
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        strictDeps = true;
        # The read-only update installCheck serves HTTP on loopback.
        __darwinAllowLocalNetworking = true;

        passthru = {
          inherit
            nativePackage
            bundledSkills
            pythonRuntimePackages
            kernelPython
            kernelRequirements
            runtimeLock
            runtimePackage
            runtimeProject
            ;
        };

        installPhase = ''
          runHook preInstall
          mkdir -p $out/bin $out/libexec $out/share
          # Copy, not symlink: daemon generation checks compare canonical executable paths.
          cp ${nativePackage}/bin/prime-agent $out/libexec/prime-agent
          cp -r ${nativePackage}/share/prime-agent $out/share/prime-agent
          chmod -R u+w $out/share/prime-agent
          # Git tag archives omit bundled catalogs. Pin production data separately;
          # catalog updates do not change the Rust source pin.
          cp ${pins.bundledCatalogs}/models/catalog.v1.json $out/share/prime-agent/models.bundled.json
          cp ${pins.bundledCatalogs}/plugins/catalog.v2.json $out/share/prime-agent/mcp-services.bundled.json
          runHook postInstall
        '';
        postFixup = ''
          makeWrapper $out/libexec/prime-agent $out/bin/prime-agent \
            --set PI_PACKAGE_DIR $out/share/prime-agent \
            --prefix PATH : ${
              lib.makeBinPath [
                kernelPython
                pkgs.bash
                pkgs.git
                pkgs.fd
                pkgs.ripgrep
                pkgs.nodejs
              ]
            } \
            --set-default PRIME_AGENT_KERNEL_PYTHON ${kernelPython}/bin/python3
        '';

        doInstallCheck = true;
        nativeInstallCheckInputs = [ pkgs.versionCheckHook ];
        versionCheckProgramArg = "--version";
        preInstallCheck = ''
          export HOME=$(mktemp -d)
          export DO_NOT_TRACK=1
          export PI_OFFLINE=1
          ${kernelPython}/bin/python3 ${src}/scripts/release/bundle_catalog.py verify --out $out/share/prime-agent
          # Schema validation intentionally accepts upstream fixture catalogs.
          ${kernelPython}/bin/python3 - "$out/share/prime-agent" <<'PY'
          import json
          import pathlib
          import sys
          root = pathlib.Path(sys.argv[1])
          models = json.loads((root / "models.bundled.json").read_text())["models"]
          services = json.loads((root / "mcp-services.bundled.json").read_text())["entries"]
          assert all(not model["id"].startswith("fixture-") for model in models)
          assert all(service["service"] != "fixture" for service in services)
          PY
          $out/bin/prime-agent --prime-agent-bootstrap
          mkdir -p "$HOME/.prime/agent"
          printf '%s\n' '{"updateChannel":"stable"}' > "$HOME/.prime/agent/settings.json"
          cp "$HOME/.prime/agent/settings.json" "$TMPDIR/settings-before.json"
          # Exercise read-only checks through the wrapper with isolated environments.
          ${kernelPython}/bin/python3 ${./prime-agent-update-readonly.py} "$out/bin/prime-agent"
          ${kernelPython}/bin/python3 ${./prime-agent-runtime-check.py} "$out/bin/prime-agent" "${kernelPython}/bin/python3" "${lib.getExe pkgs.git}"
          for target in nightly rollback archive coordinator daemon-restart; do
            case "$target" in
              nightly) set -- update --nightly ;;
              rollback) set -- update --rollback ;;
              archive) set -- update --archive /nonexistent --source https://example.invalid ;;
              coordinator)
                set -- update --internal-update-restart-coordinator \
                  --daemon-socket "$TMPDIR/coordinator.sock" \
                  --internal-update-restart-status "$TMPDIR/coordinator/status.json"
                ;;
              daemon-restart)
                set -- update --internal-update-restart-daemon \
                  --daemon-socket "$TMPDIR/daemon-restart.sock"
                ;;
            esac
            if $out/bin/prime-agent "$@" > "$TMPDIR/self-update-refusal.log" 2>&1; then
              echo "Nix-managed self-update unexpectedly succeeded" >&2
              exit 1
            else
              test "$?" -eq 75
            fi
            grep -Fq "managed by Nix" "$TMPDIR/self-update-refusal.log"
            cmp "$HOME/.prime/agent/settings.json" "$TMPDIR/settings-before.json"
            test ! -e "$HOME/.local"
          done
          test ! -e "$TMPDIR/coordinator"
          test ! -e "$TMPDIR/coordinator.sock"
          test ! -e "$TMPDIR/daemon-restart.sock"
          $out/bin/prime-agent package update
          cmp "$HOME/.prime/agent/settings.json" "$TMPDIR/settings-before.json"
        '';

        inherit (nativePackage) meta;
      };
  optionalPackages = config.modules.core.lib.mkOptionalPackages [
    {
      package = cfg.package;
      warning = "prime-agent: no supported build for system ${hp.system}";
    }
  ];
in
{
  options.modules.development.primeAgent = {
    enable = lib.mkEnableOption "Prime Agent (RLM coding/research agent)";

    package = config.modules.core.lib.mkOptionalPackageOption {
      default = primeAgentPackage;
      defaultText = lib.literalExpression "prime-agent built from the pinned Rust source release";
      description = "prime-agent package (null on unsupported systems)";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = optionalPackages.packages;
    warnings = optionalPackages.warnings;
  };
}
