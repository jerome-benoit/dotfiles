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
  # Workaround: Nixpkgs installs Cursor as cursor-agent, not the generic agent.
  # Remove when Nixpkgs exports an agent alias or upstream detects and launches cursor-agent.
  aoePackage =
    if baseAoePackage == null then
      null
    else
      baseAoePackage.overrideAttrs (previousAttrs: {
        patches = (previousAttrs.patches or [ ]) ++ [
          ../../../patches/agent-of-empires-cursor-executable.patch
          # Workaround: Read the shell token without CLI startup, stale URLs or partial writes.
          # Remove when the pinned AoE supports read-only lookup and safe URL publication across rotation and restart.
          ../../../patches/agent-of-empires-read-only-token.patch
        ];
        env = (previousAttrs.env or { }) // {
          NIX_AOE_WHICH = "${pkgs.which}/bin/which";
        };
      });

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

  exportAoeToken =
    config.programs.zsh.enable
    && cfg.package != null
    && aoePackage != null
    && cfg.package.outPath == aoePackage.outPath;

  refreshAoeToken = ''
    emulate -L zsh
    unsetopt XTRACE
    local token
    if token="$(${cfg.package}/bin/aoe url --token-only 2>/dev/null)" && [[ -n "$token" ]]; then
      export AOE_SERVER_TOKEN="$token"
    else
      unset AOE_SERVER_TOKEN
    fi
  '';
  refreshAoeBatchToken = ''
    () {
      unset AOE_EXPORT_SERVER_TOKEN
      if [[ "''${_hm_aoe_export_server_token:-}" == 1 ]]; then
        ${refreshAoeToken}
      else
        unset AOE_SERVER_TOKEN
      fi
      unset _hm_aoe_export_server_token
    }
  '';
in
{
  options.modules.development.aoe = {
    enable = lib.mkEnableOption "Agent of Empires (aoe) configuration";

    enableWeb = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether to build with embedded web dashboard (aoe-with-web)";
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

    home.file = lib.mkIf exportAoeToken {
      "${config.lib.zsh.dotDirRel or "."}/.zshenv".text = lib.mkMerge [
        (lib.mkBefore ''
          if [[ ! -o interactive ]]; then
            # Consume only the launch-time request, before startup fills the environment.
            unset _hm_aoe_export_server_token AOE_SERVER_TOKEN
            if [[ "''${AOE_EXPORT_SERVER_TOKEN:-}" == 1 ]]; then
              typeset -g +x _hm_aoe_export_server_token=1
            fi
            unset AOE_EXPORT_SERVER_TOKEN
          fi
        '')
        (lib.mkAfter ''
          if [[ ! -o interactive && ! -o login ]]; then
            ${refreshAoeBatchToken}
          fi
        '')
      ];
    };

    programs.zsh = lib.mkIf exportAoeToken {
      loginExtra = lib.mkAfter ''
        if [[ ! -o interactive ]]; then
          ${refreshAoeBatchToken}
        fi
      '';
      initContent = lib.mkAfter ''
        _aoe_refresh_server_token() {
          ${refreshAoeToken}
        }

        autoload -Uz add-zsh-hook
        add-zsh-hook preexec _aoe_refresh_server_token
        _aoe_refresh_server_token
      '';
    };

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
