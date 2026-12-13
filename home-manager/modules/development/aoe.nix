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
  unselectedGrants = lib.subtractLists pluginIds (builtins.attrNames cfg.pluginGrants);
  selectedPlugins = lib.genAttrs pluginIds (id: availablePlugins.${id});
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
            path = pkgs.writeText "aoe-plugin-grants.json" (builtins.toJSON cfg.pluginGrants);
          }
        ]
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
            # Workaround: upstream has no read-only catalog for package-managed plugins.
            # Remove when AoE can load a declarative catalog without granting capabilities.
            ../../../patches/agent-of-empires-nix-plugin-catalog.patch
          ];
          env = (previousAttrs.env or { }) // {
            NIX_AOE_WHICH = "${pkgs.which}/bin/which";
            NIX_STORE_DIR = builtins.storeDir;
            AOE_NIX_PLUGIN_NODE = "${pkgs.nodejs-slim_22}/bin/node";
          };
          passthru =
            (previousAttrs.passthru or { })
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
        Delivery does not grant capabilities or install companion agent extensions.
      '';
    };

    pluginGrants = lib.mkOption {
      type = lib.types.attrsOf (lib.types.strMatching "sha256:[0-9a-f]{64}");
      default = { };
      description = ''
        Explicit capability approvals for selected package-managed plugins,
        keyed by plugin ID with the reviewed AoE source tree hash as the value.
        An approval for a different tree does not activate the installed plugin.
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
          "settl"
          "hermes"
          "kiro"
          "qwen"
          "antigravity"
          "kimi"
          "prime-agent"
          "omp"
        ]
      );
      default = "opencode";
      description = ''
        Agent ID written as session.default_tool when creating config.toml.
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
          (cfg.plugins == null || cfg.plugins == [ ]) && cfg.pluginGrants == { }
          || (cfg.package != null && (cfg.package.aoePluginCatalog or null) == pluginCatalog);
        message = "aoe: explicit plugin selections and grants require the package-managed plugin catalog";
      }
    ];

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
