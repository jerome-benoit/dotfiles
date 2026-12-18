{ pkgs }:

let
  inherit (pkgs) lib;
  pins = builtins.fromJSON (builtins.readFile ./pins/aoe-plugins.json);
  system = pkgs.stdenv.hostPlatform.system;
  node = pkgs.nodejs-slim_22;
  python = pkgs.python313;

  sources = lib.mapAttrs (
    _: pin:
    pkgs.fetchFromGitHub {
      owner = "agent-of-empires";
      inherit (pin) repo rev hash;
    }
  ) pins.plugins;

  mkPlugin =
    id: attrs:
    let
      pin = pins.plugins.${id};
    in
    pkgs.stdenvNoCC.mkDerivation (
      {
        pname = pin.repo;
        inherit (pin) version;
        src = sources.${id};
        passthru = { inherit (pin) treeHash; };
        strictDeps = true;
        dontUnpack = true;
        dontConfigure = true;
        dontBuild = true;
        # Fixup hooks can rewrite shebangs in the attested source files.
        dontFixup = true;
        installPhase = ''
          runHook preInstall
          mkdir -p "$out"
          cp -R "$src/." "$out/"
          runHook postInstall
        '';
      }
      // attrs
    );

  # Install only the wheels selected by the tagged uv.lock, without resolving.
  installWheels =
    wheels:
    let
      filenames = map (wheel: lib.escapeShellArg (baseNameOf wheel.url)) wheels;
    in
    ''
      wheelsDir=$(mktemp -d)
      ${lib.concatMapStringsSep "\n" (
        wheel: ''ln -s ${pkgs.fetchurl wheel} "$wheelsDir"/${lib.escapeShellArg (baseNameOf wheel.url)}''
      ) wheels}
      (
        cd "$wheelsDir"
        PYTHONPATH=${python.pkgs.installer}/${python.sitePackages} \
          ${python}/bin/python3 -m installer --no-compile-bytecode \
          --prefix "$out/.aoe-build" ${lib.concatStringsSep " " filenames}
      )
    '';

  wrapPython =
    {
      name,
      launcher,
      hasWheels ? false,
      toolPath,
    }:
    ''
      # Drop the -c placeholder so the worker sees the launcher as argv[0].
      makeWrapper ${python}/bin/python3 "$out/${launcher}" \
        --set PYTHONPATH "$out/src${lib.optionalString hasWheels ":$out/.aoe-build/${python.sitePackages}"}" \
        --prefix PATH : "${toolPath}" \
        --add-flags "-s -B -c" \
        --add-flag 'import sys; sys.argv.pop(0); from aoe_${name}_plugin.main import main; raise SystemExit(main())' \
        --add-flag "$out/${launcher}"
    '';

  pythonWorker =
    name: extraWheels:
    let
      wheels = pins.pythonWheels;
    in
    {
      nativeBuildInputs = [ pkgs.makeWrapper ];
      postInstall =
        installWheels (wheels.shared ++ wheels.${name} ++ extraWheels)
        + "\n"
        + wrapPython {
          inherit name;
          launcher = ".aoe-build/venv/bin/aoe-${name}-worker";
          hasWheels = true;
          toolPath = lib.makeBinPath [
            pkgs.gitMinimal
            pkgs.gh
          ];
        };
    };

  cronWorker = pkgs.rustPlatform.buildRustPackage {
    pname = "plugin-cron-worker";
    inherit (pins.plugins."agent-of-empires.cron") version cargoHash;
    src = sources."agent-of-empires.cron";
    cargoBuildFlags = [ "--locked" ];
    doCheck = false;
  };

  unpackFreebufDependencies = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (name: pin: ''
      mkdir -p .aoe-build/node_modules/${name}
      tar -xzf ${pkgs.fetchurl pin} --strip-components=1 -C .aoe-build/node_modules/${name}
    '') pins.freebufBuildDependencies
  );

  recipes = {
    "agent-of-empires.aoe-freebuf" = {
      nativeBuildInputs = [
        node
        pkgs.makeWrapper
      ];
      dontUnpack = false;
      dontBuild = false;
      # FreeBuf has no runtime npm dependencies. Only the compiler and its
      # type declarations are needed from the tagged package-lock.json.
      buildPhase = ''
        runHook preBuild
        ${unpackFreebufDependencies}
        node .aoe-build/node_modules/typescript/lib/tsc.js -p tsconfig.build.json
        runHook postBuild
      '';
      postInstall = ''
        mkdir -p "$out/.aoe-build"
        cp -R .aoe-build/dist "$out/.aoe-build/"
        makeWrapper ${node}/bin/node "$out/.aoe-build/node/bin/aoe-freebuf-worker" \
          --add-flag "$out/.aoe-build/dist/index.js"
      '';
    };
    "agent-of-empires.cron" = {
      postInstall = ''
        install -Dm755 ${cronWorker}/bin/plugin-cron-worker \
          "$out/.aoe-build/cargo-target/release/plugin-cron-worker"
      '';
    };
    # Desks is pure-stdlib Python with two entry points: the worker and the
    # terminal program.
    "agent-of-empires.desks" = {
      nativeBuildInputs = [ pkgs.makeWrapper ];
      postInstall = ''
        makeWrapper ${python}/bin/python3 "$out/.aoe-build/bin/desks-worker" \
          --set PYTHONPATH "$out" \
          --set PYTHONDONTWRITEBYTECODE 1 \
          --prefix PATH : "${
            lib.makeBinPath [
              pkgs.gitMinimal
              pkgs.gh
            ]
          }" \
          --add-flags "-P -s -m desks"
        makeWrapper ${python}/bin/python3 "$out/.aoe-build/bin/desk-terminal" \
          --set PYTHONPATH "$out" \
          --set PYTHONDONTWRITEBYTECODE 1 \
          --prefix PATH : "${
            lib.makeBinPath [
              pkgs.gitMinimal
              pkgs.gh
            ]
          }" \
          --add-flags "-P -s -m desk_terminal"
      '';
    };
    "agent-of-empires.github" = pythonWorker "github" [ pins.pythonWheels.pyyaml.${system} ];
    # Kanban ships its bundled worker and page. The AoE host supplies Node
    # for the manifest's `node dist/worker.js` command.
    "agent-of-empires.kanban" = { };
    "agent-of-empires.linear" = pythonWorker "linear" [ ];
    # These manifests declare integrations, not worker processes.
    # Grok Build must already be on the host's PATH.
    "agent-of-empires.grok" = { };
    "agent-of-empires.omp" = { };
    "agent-of-empires.opencode" = { };
  }
  // lib.optionalAttrs (system == "aarch64-darwin") {
    "agent-of-empires.reminders" = {
      nativeBuildInputs = [
        pkgs.makeWrapper
        pkgs.unzip
      ];
      postInstall = ''
        # Preserve the signed upstream binary. Access to Apple Reminders
        # still requires the user's macOS privacy permission.
        mkdir -p "$out/.aoe-build/bin"
        unzip -q ${pkgs.fetchurl pins.remindctl} remindctl -d "$out/.aoe-build/bin"
      ''
      + wrapPython {
        name = "reminders";
        launcher = ".aoe-build/bin/aoe-reminders-worker";
        toolPath = "$out/.aoe-build/bin";
      };
    };
  };
in
lib.optionalAttrs (builtins.elem system [
  "x86_64-linux"
  "aarch64-darwin"
]) (lib.mapAttrs mkPlugin recipes)
