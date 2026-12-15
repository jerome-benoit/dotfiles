{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  cfg = config.modules.development.aoe;
  system = pkgs.stdenv.hostPlatform.system;

  aoePackages = inputs.agent-of-empires.packages.${system} or { };
  baseAoePackage =
    if cfg.enableWeb then aoePackages.aoe-with-web or null else aoePackages.default or null;
  availablePlugins = import ./aoe-plugins.nix { inherit pkgs; };
  pluginIds = if cfg.plugins == null then builtins.attrNames availablePlugins else cfg.plugins;
  unknownPlugins = lib.subtractLists (builtins.attrNames availablePlugins) pluginIds;
  selectedPlugins = lib.genAttrs pluginIds (id: availablePlugins.${id});
  pluginGrants =
    if cfg.pluginGrants == null then
      lib.mapAttrs (_: plugin: plugin.treeHash) selectedPlugins
    else
      cfg.pluginGrants;
  unselectedGrants = lib.subtractLists pluginIds (builtins.attrNames pluginGrants);
  packageCatalog = cfg.package.aoePluginCatalog or null;
  packageCatalogKnown = cfg.package == null || cfg.package ? aoePluginCatalog;
  packageEntries = if packageCatalog == null then { } else packageCatalog.entries or null;
  canonicalCatalogPath =
    name: lib.all (part: part != "" && part != "." && part != "..") (lib.splitString "/" name);
  packagePluginEntries = lib.filter (lib.hasPrefix "plugins/") (builtins.attrNames packageEntries);
  grantsFile = packageEntries."grants.json" or null;
  packageGrants = if grantsFile == null then { } else builtins.fromJSON grantsFile.text;
  pluginCatalog =
    if unknownPlugins != [ ] then
      throw "aoe: plugins unavailable on ${system}: ${lib.concatStringsSep ", " unknownPlugins}"
    else if unselectedGrants != [ ] then
      throw "aoe: grants for unselected plugins: ${lib.concatStringsSep ", " unselectedGrants}"
    else if pluginIds == [ ] then
      null
    else
      pkgs.linkFarm "aoe-plugin-catalog" (
        lib.mapAttrsToList (id: path: {
          name = "plugins/${id}";
          inherit path;
        }) selectedPlugins
        ++ [
          {
            name = "grants.json";
            path = pkgs.writeText "aoe-plugin-grants.json" (builtins.toJSON pluginGrants);
          }
        ]
        ++ lib.optional (selectedPlugins ? "agent-of-empires.kanban") {
          name = "node";
          path = "${pkgs.nodejs-slim_22}/bin/node";
        }
      );
  pluginWebFrontend = aoePackages.aoe-web-frontend.overrideAttrs (previousAttrs: {
    patches = (previousAttrs.patches or [ ]) ++ [
      ../../../patches/agent-of-empires-nix-plugin-catalog-web.patch
    ];
  });
  # Workaround: Nixpkgs installs Cursor as cursor-agent, not the generic agent.
  # Remove when Nixpkgs exports an agent alias or upstream detects and launches cursor-agent.
  aoeUnwrapped =
    if baseAoePackage == null then
      null
    else
      baseAoePackage.overrideAttrs (
        previousAttrs:
        {
          patches = (previousAttrs.patches or [ ]) ++ [
            ../../../patches/agent-of-empires-cursor-executable.patch
            # Workaround: upstream truncates serve.url in place and keeps stale URLs across restarts.
            # Remove when upstream publishes serve.url atomically and invalidates it on restart.
            ../../../patches/agent-of-empires-serve-url-safety.patch
            # Workaround: upstream cannot load a read-only package-managed plugin catalog.
            # Remove when AoE preserves manual precedence and explicit capability approval for that catalog.
            ../../../patches/agent-of-empires-nix-plugin-catalog.patch
          ];
          env = (previousAttrs.env or { }) // {
            NIX_AOE_WHICH = "${pkgs.which}/bin/which";
            NIX_STORE_DIR = builtins.storeDir;
          };
          passthru =
            (previousAttrs.passthru or { })
            // {
              aoePluginCatalog = null;
            }
            // lib.optionalAttrs cfg.enableWeb {
              inherit (pluginWebFrontend) npmDeps;
              aoeWebFrontend = pluginWebFrontend;
            };
        }
        // lib.optionalAttrs cfg.enableWeb {
          AOE_WEB_DIST = "${pluginWebFrontend}/dist";
        }
      );

  aoePackage =
    if aoeUnwrapped == null then
      null
    else
      pkgs.stdenvNoCC.mkDerivation {
        inherit (aoeUnwrapped) pname version meta;
        passthru = aoeUnwrapped.passthru // {
          inherit aoeUnwrapped;
          aoePluginCatalog = pluginCatalog;
          aoePlugins = selectedPlugins;
        };
        dontUnpack = true;
        dontConfigure = true;
        dontBuild = true;
        dontFixup = true;
        installPhase = ''
          runHook preInstall
          # AoE locates the catalog relative to the running executable.
          cp -a "${aoeUnwrapped}/." "$out"
          ${lib.optionalString (pluginCatalog != null) ''
            chmod u+w "$out" "$out/share"
            mkdir -p "$out/share/aoe"
            chmod u+w "$out/share/aoe"
            ln -s "${pluginCatalog}" "$out/share/aoe/plugin-catalog"
          ''}
          ${lib.optionalString (selectedPlugins ? "agent-of-empires.aoe-freebuf") ''
            mkdir -p "$out/libexec"
            chmod u+w "$out/libexec"
            ln -s ../bin/aoe "$out/libexec/aoe-freebuf-tmux"
          ''}
          runHook postInstall
        '';
      };

  aoeConfig = ''
    [theme]
    name = "${cfg.theme}"

    [session]
    default_tool = "${cfg.defaultTool}"
  '';

  optionalPackages = config.modules.core.lib.mkOptionalPackages [
    {
      package = cfg.package;
      warning = "aoe: package not available for system ${system}";
    }
  ];

in
{
  options.modules.development.aoe = {
    enable = lib.mkEnableOption "Agent of Empires (aoe) configuration";

    enableWeb = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether to build with embedded web dashboard (aoe-with-web)";
    };

    plugins = lib.mkOption {
      type = lib.types.nullOr (lib.types.listOf lib.types.str);
      default = null;
      example = [
        "agent-of-empires.github"
        "agent-of-empires.kanban"
      ];
      description = ''
        External plugin IDs delivered by the default AoE package. Null selects
        all featured plugins supported on this platform. An empty list selects none.
        AoE cannot update or uninstall a package-managed copy. Its settings and
        enabled state remain editable. Existing manual installations with the
        same ID take precedence; removing them preserves settings and the enabled
        state if the package-managed copy takes over. To install a manual copy
        of a package-managed plugin, first deselect its ID, remove any grant
        for it, and switch the daemon to the new generation.
        Delivery does not install companion agent extensions. After applying the
        generation, use its binary to run `aoe serve --restart` if the daemon
        is running, or `aoe serve` otherwise. A TUI left open can relaunch the
        old binary.
        Reminders requires Apple Silicon, macOS 14 or later, and permission to
        access Reminders.
      '';
    };

    pluginGrants = lib.mkOption {
      type = lib.types.nullOr (lib.types.attrsOf (lib.types.strMatching "sha256:[0-9a-f]{64}"));
      description = ''
        Capability grants for the package-managed catalog. When unset or null,
        the default package grants every selected plugin its pinned source tree
        hash, including after pin updates. A custom package keeps its embedded
        grants. An explicit map replaces the defaults; use an empty map for none.
        Explicit selections and grants for a custom package require a matching
        `linkFarm` catalog and an unmodified `writeText` recipe for any grants file.
        Activation verifies the catalog beside the resolved native `aoe` binary.
        For an explicit grant, use the `tree hash` from `aoe plugin info <id>`.
        If a manual copy takes precedence, use the Nix pin's `treeHash`.
        Apply Home Manager and restart the daemon. Grants cover source, not
        packaged executables or dependencies, and do not apply to manual copies.
      '';
    };

    package = config.modules.core.lib.mkOptionalPackageOption {
      default = aoePackage;
      defaultText = lib.literalExpression "aoePackage";
      description = "Agent of Empires package";
      example = lib.literalExpression "inputs.agent-of-empires.packages.\${system}.default";
    };

    theme = lib.mkOption {
      type = lib.types.enum [
        "zinc"
        "light"
        "phosphor"
        "tokyo-night-storm"
        "catppuccin-latte"
        "dracula"
        "empire"
        "rose-pine"
        "deep-ocean"
      ];
      default = "tokyo-night-storm";
      description = "Built-in TUI theme written only when creating config.toml and defaultTool is non-null.";
    };

    defaultTool = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.enum [
          "claude"
          "opencode"
          "vibe"
          "codex"
          "gemini"
          "cursor"
          "copilot"
          "pi"
          "droid"
          "hermes"
          "kiro"
          "qwen"
          "antigravity"
          "kimi"
          "prime-agent"
          "omp"
          "freebuff"
          "grok"
        ]
      );
      default = "opencode";
      description = ''
        Agent ID written as session.default_tool when creating config.toml.
        The `freebuff` and `grok` IDs require the corresponding plugin to be enabled and approved.
        Grok Build must be available on PATH as `grok`.
        This does not install the agent. Set to null to skip config creation.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = optionalPackages.packages;

    warnings = optionalPackages.warnings;

    assertions = [
      {
        assertion =
          (cfg.plugins == null && cfg.pluginGrants == null)
          || (
            packageCatalogKnown
            && packageEntries != null
            && lib.all canonicalCatalogPath (builtins.attrNames packageEntries)
            && (
              packageCatalog == null
              || packageCatalog.drvPath == (pkgs.linkFarm packageCatalog.name packageEntries).drvPath
            )
            && (
              grantsFile == null
              || (
                grantsFile ? text && grantsFile.drvPath == (pkgs.writeText grantsFile.name grantsFile.text).drvPath
              )
            )
            && (
              cfg.plugins == null
              || (
                !(packageEntries ? plugins)
                && unknownPlugins == [ ]
                && packagePluginEntries == map (id: "plugins/${id}") (builtins.attrNames selectedPlugins)
              )
            )
            && (cfg.pluginGrants == null || cfg.pluginGrants == packageGrants)
          );
        message = "aoe: explicit plugin selections and grants must match the installed package's catalog";
      }
    ];

    home.activation.aoeVerifyCatalog =
      lib.mkIf (cfg.package != null && (cfg.plugins != null || cfg.pluginGrants != null))
        (
          lib.hm.dag.entryBefore [ "writeBoundary" ] ''
            (
              exe=$(${lib.getExe' pkgs.coreutils "realpath"} -e -- ${lib.escapeShellArg (lib.getExe' cfg.package "aoe")})
              bin=''${exe%/*}
              package=''${bin%/*}
              store=$(${lib.getExe' pkgs.coreutils "realpath"} -e -- ${lib.escapeShellArg builtins.storeDir})
              if [[ ''${bin##*/} != bin || ''${package%/*} != "$store" ]]; then
                echo "aoe: the resolved native binary must live in a store package's bin directory" >&2
                exit 1
              fi
              case "$(${lib.getExe' pkgs.coreutils "od"} -An -tx1 -N4 -- "$exe")" in
                " 7f 45 4c 46"|" cf fa ed fe"|" ca fe ba be"|" ca fe ba bf") ;;
                *)
                  echo "aoe: cannot verify the plugin catalog of a wrapper executable" >&2
                  exit 1
                  ;;
              esac
              catalog=$(${lib.getExe' pkgs.coreutils "realpath"} -e -- "$package/share/aoe/plugin-catalog" 2>/dev/null || true)
              expected=${lib.escapeShellArg (if packageCatalog == null then "" else toString packageCatalog)}
              if [[ "$catalog" != "$expected" ]]; then
                echo "aoe: the resolved binary's plugin catalog does not match the configured catalog" >&2
                exit 1
              fi
            )
          ''
        );

    home.activation.aoeConfig = lib.mkIf (cfg.package != null && cfg.defaultTool != null) (
      lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        (
          aoeHome=${lib.escapeShellArg config.home.homeDirectory}
          # Activation may still inherit the previous session's XDG environment.
          ${config.lib.shell.exportAll (
            lib.optionalAttrs (config.home.sessionVariables ? XDG_CONFIG_HOME) {
              inherit (config.home.sessionVariables) XDG_CONFIG_HOME;
            }
          )}
          # Without a declared export, match upstream's environment lookup.
          if [[ "''${XDG_CONFIG_HOME-}" == /* ]]; then
            aoeXdgBase=$XDG_CONFIG_HOME
          else
            aoeXdgBase="$aoeHome/.config"
          fi
          aoeConfigDir="$aoeXdgBase/agent-of-empires"
          ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
            # Resolve existing layouts during activation, without moving user data.
            aoeLegacyDir="$aoeHome/.agent-of-empires"
            if [[ ! -e "$aoeConfigDir" ]]; then
              if [[ -e "$aoeLegacyDir" || "''${XDG_CONFIG_HOME-}" != /* ]]; then
                aoeConfigDir=$aoeLegacyDir
              fi
            fi
          ''}
          aoeConfigFile="$aoeConfigDir/config.toml"
          run mkdir -p -- "$aoeConfigDir"
          if [[ ! -e "$aoeConfigFile" && ! -L "$aoeConfigFile" ]]; then
            run ${lib.getExe pkgs.bash} -c 'cat > "$1"' -- "$aoeConfigFile" << 'EOF'
        ${aoeConfig}
        EOF
          fi
        )
      ''
    );
  };
}
