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
  catalogProbe = if packageCatalog == null then "none" else "catalog ${packageCatalog}";
  packageCatalogKnown = cfg.package == null || cfg.package ? aoePluginCatalog;
  packageEntries = if packageCatalog == null then { } else packageCatalog.entries or null;
  canonicalCatalogPath =
    name: lib.all (part: part != "" && part != "." && part != "..") (lib.splitString "/" name);
  packagePluginEntries = lib.filter (lib.hasPrefix "plugins/") (builtins.attrNames packageEntries);
  grantsFile = packageEntries."grants.json" or null;
  packageGrants = if grantsFile == null then { } else builtins.fromJSON grantsFile.text;
  ompId = "agent-of-empires.omp";
  ompPlugin = availablePlugins.${ompId} or null;
  installOmpExtension =
    ompPlugin != null
    && (packageEntries."plugins/${ompId}" or null) == ompPlugin
    && grantsFile ? text
    && (packageGrants.${ompId} or null) == ompPlugin.treeHash;
  explicitGrantIds = builtins.attrNames (if cfg.pluginGrants == null then { } else cfg.pluginGrants);
  checkedPluginIds = lib.unique (lib.optionals (cfg.plugins != null) pluginIds ++ explicitGrantIds);
  matchesRecipe =
    actual: expected: actual.drvPath == expected.drvPath && toString actual == toString expected;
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
  aoeUnwrapped =
    if baseAoePackage == null then
      null
    else
      baseAoePackage.overrideAttrs (
        previousAttrs:
        {
          patches = (previousAttrs.patches or [ ]) ++ [
            # Publish serve.url atomically and invalidate stale URLs on restart.
            ../../../patches/agent-of-empires-serve-url-safety.patch
            # Load the read-only Nix catalog without displacing manual installations.
            ../../../patches/agent-of-empires-nix-plugin-catalog.patch
          ];
          env = (previousAttrs.env or { }) // {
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
        The granted OMP plugin supplies its matching extension to the default
        host OMP profile. An enabled OMP companion package takes precedence.
        Other companion extensions are not installed.
        Use the new binary to run `aoe serve --restart` for a running daemon,
        or `aoe serve` otherwise. An open TUI can relaunch the old binary.
        Reminders requires Apple Silicon, macOS 14 or later, and permission to
        access Reminders.
      '';
    };

    pluginGrants = lib.mkOption {
      type = lib.types.nullOr (lib.types.attrsOf (lib.types.strMatching "sha256:[0-9a-f]{64}"));
      description = ''
        Capability grants keyed by Nix-managed plugin ID, with pinned source
        tree hashes as values. When unset or null, the default package approves
        all selected plugins, including after pin updates. A custom package
        keeps its embedded grants. An explicit map replaces the defaults;
        `{ }` disables Nix-managed grants.
        For a custom package, explicit selections and grants must match its
        catalog. Activation fails if AoE cannot report that catalog.
        Use the `tree hash` from `aoe plugin info <id>`, or the Nix pin's
        `treeHash` if a manual copy takes precedence. Apply Home Manager and
        restart AoE from the new generation.
        Grants cover plugin sources, not built executables or dependencies,
        and do not apply to manual copies.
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
    warnings = optionalPackages.warnings;

    assertions = [
      {
        assertion =
          (cfg.plugins == null && cfg.pluginGrants == null)
          || (
            packageCatalogKnown
            && packageEntries != null
            && lib.all canonicalCatalogPath (builtins.attrNames packageEntries)
            # Reconstruct the recipes so evaluation checks the files activation will read.
            && (
              packageCatalog == null
              || matchesRecipe packageCatalog (pkgs.linkFarm packageCatalog.name packageEntries)
            )
            && (
              grantsFile == null
              || (grantsFile ? text && matchesRecipe grantsFile (pkgs.writeText grantsFile.name grantsFile.text))
            )
            && (
              cfg.plugins == null
              || (
                !(packageEntries ? plugins)
                && unknownPlugins == [ ]
                && packagePluginEntries == map (id: "plugins/${id}") (builtins.attrNames selectedPlugins)
                && lib.subtractLists pluginIds (builtins.attrNames packageGrants) == [ ]
              )
            )
            && (
              cfg.pluginGrants == null
              || (
                cfg.pluginGrants == packageGrants
                && lib.all (id: canonicalCatalogPath id && !lib.hasInfix "/" id) explicitGrantIds
                && (packageEntries ? plugins || lib.all (id: packageEntries ? "plugins/${id}") explicitGrantIds)
              )
            )
          );
        message = "aoe: explicit plugin selections and grants must match the installed package's catalog";
      }
    ];

    home = {
      packages = optionalPackages.packages;
      file.".omp/agent/extensions/agent-of-empires-omp.ts" = lib.mkIf installOmpExtension {
        text = ''
          import { importExtensionModule } from "@oh-my-pi/pi-coding-agent/extensibility/extensions/loader";
          import { getEnabledPlugins } from "@oh-my-pi/pi-coding-agent/extensibility/plugins/loader";

          export default async function (pi) {
            const cwd = process.cwd();
            const plugins = await getEnabledPlugins(cwd);
            if (plugins.some(plugin => plugin.name === "@agent-of-empires/omp-integration")) return;

            const { factory, error } = await importExtensionModule("${ompPlugin}/omp-extension/index.ts", cwd);
            if (!factory) throw new Error(error ?? "AoE OMP companion has no extension factory");
            return factory(pi);
          }
        '';
      };
      activation = {
        aoeVerifyCatalog =
          lib.mkIf (cfg.package != null && (cfg.plugins != null || cfg.pluginGrants != null))
            (
              lib.hm.dag.entryBefore [ "writeBoundary" ] ''
                (
                  catalog=$(${lib.escapeShellArg (lib.getExe' cfg.package "aoe")} __nix-plugin-catalog) || {
                    echo "aoe: the installed executable cannot report its plugin catalog" >&2
                    exit 1
                  }
                  expected=${lib.escapeShellArg catalogProbe}
                  if [[ "$catalog" != "$expected" ]]; then
                    echo "aoe: the plugin catalog reported by AoE does not match the configured catalog" >&2
                    exit 1
                  fi
                  ${lib.optionalString (checkedPluginIds != [ ]) ''
                    for id in ${lib.escapeShellArgs checkedPluginIds}; do
                      if [[ ! -d "''${catalog#catalog }/plugins/$id" ]]; then
                        echo "aoe: selected or granted plugin is not a directory in the installed catalog: $id" >&2
                        exit 1
                      fi
                    done
                  ''}
                )
              ''
            );

        aoeConfig = lib.mkIf (cfg.package != null && cfg.defaultTool != null) (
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
    };
  };
}
