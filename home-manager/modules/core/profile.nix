{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.modules.core.profile;
  constants = config.modules.core.constants;

  desktopModules = {
    core.email = true;
    shell = {
      direnv = true;
      eza = true;
      fd = true;
      fzf = true;
      mise = true;
      ripgrep = true;
      zoxide = true;
      zsh = true;
    };

    development = {
      aoe = {
        enable = true;
        enableWeb = true;
      };
      bun = true;
      caveman = true;
      ccusage = true;
      claudeCode = true;
      colibri = true;
      cursorCli = true;
      gh = true;
      git = true;
      haiProxy = {
        enable = pkgs.stdenv.hostPlatform.isDarwin;
        enableService = pkgs.stdenv.hostPlatform.isDarwin;
      };
      herdr = {
        enable = true;
        enableDesktop = true;
      };
      hermesAgent = {
        enable = true;
        enableDashboard = true;
        enableDesktop = true;
        enableGateway = true;
      };
      lazygit = true;
      msgraphCli = true;
      ollama = {
        enable = true;
        enableService = pkgs.stdenv.hostPlatform.isLinux;
      };
      omp = true;
      opencode = {
        enable = true;
        enableDesktop = true;
      };
      openspec = true;
      pi = true;
      primeAgent = true;
      qmd = true;
    };

    programs = {
      alacritty = true;
      btop = true;
      ghostty = true;
      glow = true;
      himalaya = true;
      lazydocker = true;
      ortie = true;
      ssh = true;
      sshm = true;
      sway = true;
      syncthing = true;
      tmux = true;
      zellij = true;
    };

    editors = {
      neovim = {
        enable = true;
        plugins = {
          opencode = true;
        };
      };
      vim = true;
    };
  };

  serverModules = {
    core.email = false;
    shell = {
      direnv = false;
      eza = false;
      fd = true;
      fzf = true;
      mise = true;
      ripgrep = true;
      zoxide = false;
      zsh = true;
    };

    development = {
      aoe = {
        enable = false;
        enableWeb = false;
      };
      bun = false;
      caveman = false;
      ccusage = false;
      claudeCode = false;
      colibri = true;
      cursorCli = false;
      gh = false;
      git = true;
      haiProxy = {
        enable = false;
        enableService = false;
      };
      herdr = {
        enable = false;
        enableDesktop = false;
      };
      hermesAgent = {
        enable = false;
        enableDashboard = false;
        enableDesktop = false;
        enableGateway = false;
      };
      lazygit = true;
      msgraphCli = false;
      ollama = {
        enable = pkgs.stdenv.hostPlatform.isLinux;
        enableService = false;
      };
      omp = false;
      opencode = {
        enable = false;
        enableDesktop = false;
      };
      openspec = false;
      pi = false;
      primeAgent = false;
      qmd = false;
    };

    programs = {
      alacritty = false;
      btop = true;
      ghostty = false;
      glow = true;
      himalaya = false;
      lazydocker = true;
      ortie = true;
      ssh = true;
      sshm = true;
      sway = false;
      syncthing = false;
      tmux = true;
      zellij = false;
    };

    editors = {
      neovim = {
        enable = false;
        plugins = {
          opencode = false;
        };
      };
      vim = true;
    };
  };

  profileModules = {
    ${constants.profiles.desktop} = desktopModules;
    ${constants.profiles.server} = serverModules;
  };

in
{
  options.modules.core.profile = {
    name = lib.mkOption {
      type = lib.types.enum (builtins.attrValues constants.profiles);
      default = constants.profiles.desktop;
      description = "Profile name";
    };

    modules = lib.mkOption {
      type = lib.types.submodule {
        options = {
          core = lib.mkOption {
            type = lib.types.attrsOf lib.types.bool;
            description = "Core module enable flags";
          };
          shell = lib.mkOption {
            type = lib.types.attrsOf lib.types.bool;
            description = "Shell module enable flags";
          };
          development = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.oneOf [
                lib.types.bool
                (lib.types.submodule {
                  options = {
                    enable = lib.mkOption {
                      type = lib.types.bool;
                      description = "Whether to enable this development module";
                    };
                    enableDashboard = lib.mkOption {
                      type = lib.types.bool;
                      default = false;
                      description = "Whether to enable the dashboard variant";
                    };
                    enableDesktop = lib.mkOption {
                      type = lib.types.bool;
                      default = false;
                      description = "Whether to enable the desktop variant";
                    };
                    enableGateway = lib.mkOption {
                      type = lib.types.bool;
                      default = false;
                      description = "Whether to enable the gateway variant";
                    };
                    enableService = lib.mkOption {
                      type = lib.types.bool;
                      default = false;
                      description = "Whether to enable the user service";
                    };
                    enableWeb = lib.mkOption {
                      type = lib.types.bool;
                      default = false;
                      description = "Whether to enable the web variant";
                    };
                  };
                })
              ]
            );
            description = "Development module enable flags (bool or { enable, enableDashboard, enableDesktop, enableGateway, enableService, enableWeb })";
          };
          programs = lib.mkOption {
            type = lib.types.attrsOf lib.types.bool;
            description = "Program module enable flags";
          };
          editors = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.oneOf [
                lib.types.bool
                (lib.types.submodule {
                  options = {
                    enable = lib.mkOption {
                      type = lib.types.bool;
                      description = "Whether to enable this editor module";
                    };
                    plugins = lib.mkOption {
                      type = lib.types.attrsOf lib.types.bool;
                      description = "Plugin enable flags for this editor";
                    };
                  };
                })
              ]
            );
            description = "Editor module enable flags (bool or { enable, plugins })";
          };
        };
      };
      readOnly = true;
      description = "Modules enabled for the profile";
    };
  };

  config.modules.core.profile.modules =
    if builtins.hasAttr cfg.name profileModules then
      builtins.getAttr cfg.name profileModules
    else
      throw "core.profile: unknown profile '${cfg.name}'";
}
