{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.modules.shell.zsh;
  distroId = config.modules.core.distro.id;
  distroIds = config.modules.core.distro.ids;
  profileModules = config.modules.core.profile.modules;
  mkSystemPackage = config.modules.core.lib.mkSystemPackage;
  ghTokenInit = phase: ''
    () {
      emulate -L zsh
      unsetopt XTRACE
      local gh_path token line fallback marker=' # home-manager: gh fallback'
      local -i reuse_fallback=0
      if [[ "$1" != early && "$1" != profile ]]; then
        unset GH_CLI_AUTH_TOKEN
      fi
      if [[ "$1" == profile ]]; then
        reuse_fallback=1
      elif gh_path=$(builtin whence -p gh)${lib.optionalString config.programs.gh.enable " || { [[ \"$1\" != early ]] && gh_path=${lib.escapeShellArg (lib.getExe' config.programs.gh.package "gh")}; }"}; then
        token=$("$gh_path" auth token --hostname github.com 2>/dev/null) || token=
        if [[ "$1" == early && -z "$token" ]]; then
          reuse_fallback=1
        fi
      elif [[ "$1" == early || "$1" == login ]]; then
        reuse_fallback=1
      else
        return 0
      fi

      local -a nix_config_lines
      local -i changed=0

      for line in "''${(@f)NIX_CONFIG}"; do
        if [[ "$line" == 'extra-access-tokens = github.com='*"$marker" ]]; then
          changed=1
          if (( reuse_fallback )) && [[ -z "$fallback" ]]; then
            fallback=$line
          fi
        else
          nix_config_lines+=("$line")
        fi
      done

      if [[ "$1" == profile && "''${_hm_gh_nix_fallback:-}" != refreshed ]] &&
        [[ -n "$fallback" || -z "''${_hm_gh_nix_fallback:-}" ]] &&
        gh_path=$(builtin whence -p gh); then
        token=$("$gh_path" auth token --hostname github.com 2>/dev/null) || token=
      fi

      if [[ -n "$token" ]]; then
        # Respect login configuration that removed the initial fallback.
        if [[ "$1" != login || -z "''${_hm_gh_nix_fallback:-}" ]] || (( changed )); then
          fallback="extra-access-tokens = github.com=$token$marker"
          changed=1
        fi
        if [[ "$1" != early && "$1" != profile ]]; then
          export GH_CLI_AUTH_TOKEN="$token"
        fi
      fi
      if [[ -n "$fallback" ]]; then
        nix_config_lines+=("$fallback")
      fi
      if (( changed )); then
        export NIX_CONFIG="''${(F)nix_config_lines}"
        if [[ "$1" == early || "$1" == profile ]]; then
          if [[ -n "$token" ]]; then
            _hm_gh_nix_fallback=refreshed
          elif [[ -z "''${_hm_gh_nix_fallback:-}" ]]; then
            _hm_gh_nix_fallback=inherited
          fi
        fi
      fi
    } ${phase}
  '';
in
{
  options.modules.shell.zsh = {
    enable = lib.mkEnableOption "zsh configuration";
  };

  config = lib.mkIf cfg.enable {
    home.file = lib.mkIf config.programs.zsh.enable {
      # envExtra precedes Home Manager's Zsh session variables.
      "${config.lib.zsh.dotDirRel or "."}/.zshenv".text = lib.mkAfter ''
        if [[ ! -o interactive && ! -o login ]]; then
          ${ghTokenInit "nix"}
        fi
      '';
      # Give explicit profile credentials priority before login hooks run.
      "${config.lib.zsh.dotDirRel or "."}/.zprofile".text = lib.mkAfter ''
        ${ghTokenInit "profile"}
      '';
    };

    programs.zsh = {
      enable = true;
      package = mkSystemPackage "zsh" { };
      sessionVariables = {
        NH_FLAKE = "$HOME/.nix";
        WORKSPACE = "$HOME/tmp";
        EDITOR = "vi";
        VISUAL = "vi";
        CARGO_BUILD_BUILD_DIR = "{cargo-cache-home}/build/{workspace-path-hash}";
      };
      shellAliases = {
        hm = lib.mkDefault "_hm_switch";
      };
      oh-my-zsh = {
        enable = true;
        theme = "fino";
        plugins = [
          "battery"
          "colorize"
          "deno"
          "docker"
          "docker-compose"
          "grc"
          "mvn"
          "node"
          "npm"
          "pipenv"
          "podman"
          "poetry"
          "pre-commit"
          "python"
          "rust"
          "screen"
          "sudo"
          "themes"
          "volta"
          "vscode"
          "yarn"
        ]
        ++ lib.optionals profileModules.development.bun [
          "bun"
        ]
        ++ lib.optionals profileModules.shell.direnv [
          "direnv"
        ]
        ++ lib.optionals profileModules.shell.eza [
          "eza"
        ]
        ++ lib.optionals profileModules.shell.fzf [
          "fzf"
        ]
        ++ lib.optionals profileModules.development.gh [
          "gh"
        ]
        ++ lib.optionals profileModules.development.git [
          "git"
        ]
        ++ lib.optionals profileModules.shell.mise [
          "mise"
        ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          "systemd"
        ]
        ++ lib.optionals profileModules.programs.tmux [
          "tmux"
        ]
        ++ lib.optionals profileModules.shell.zoxide [
          "zoxide"
        ]
        ++ lib.optionals (distroId == distroIds.fedora || distroId == distroIds.almalinux) [
          "dnf"
          "firewalld"
        ]
        ++ lib.optionals (distroId == distroIds.ubuntu) [
          "ubuntu"
          "ufw"
        ]
        ++ lib.optionals (distroId == distroIds.debian) [
          "debian"
        ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
          "brew"
          "iterm2"
          "macos"
          "pod"
          "xcode"
        ];
      };
      initContent = ''
        ${lib.optionalString profileModules.development.pi ''
          unalias pi 2>/dev/null || true
        ''}

        ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
          zstyle :omz:plugins:iterm2 shell-integration yes
        ''}

        _hm_switch() {
            local nix_dir="$HOME/.nix"
            local manager="$nix_dir/scripts/secrets.py"
            local gpu_env="$nix_dir/scripts/gpu-env.sh"

            (
                if ! builtin cd -- "$nix_dir"; then
                    return 1
                fi
                if ! command git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
                    echo "error: $nix_dir is not a Git checkout" >&2
                    return 1
                fi
                if [[ ! -f "$manager" ]]; then
                    echo "error: $manager not found" >&2
                    return 1
                fi
                if [[ ! -x "$gpu_env" ]]; then
                    echo "error: $gpu_env not found or not executable" >&2
                    return 1
                fi

                "$gpu_env" nix run --inputs-from . nixpkgs#python3 -- \
                    "$manager" run env NH_FLAKE=. \
                    nh home switch --impure -c "$(whoami)" "$@" -- --impure
            )
        }

        if [[ -z "$EDITOR" || "$EDITOR" == "vi" ]]; then
          if command -v nvim >/dev/null 2>&1; then
            export EDITOR="nvim"
          elif command -v vim >/dev/null 2>&1; then
            export EDITOR="vim"
          fi
        fi
        if [[ -z "$VISUAL" || "$VISUAL" == "vi" ]]; then
          export VISUAL="$EDITOR"
        fi

        if [[ -z "$SSH_CONNECTION" && "$VISUAL" == "$EDITOR" ]]; then
          _has_gui=1
          ${lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
            [[ -z "$DISPLAY" && -z "$WAYLAND_DISPLAY" ]] && _has_gui=0
          ''}

          if [[ "$_has_gui" == 1 ]]; then
            if command -v zed >/dev/null 2>&1; then
              export VISUAL="zed --wait"
            elif command -v zeditor >/dev/null 2>&1; then
              export VISUAL="zeditor --wait"
            elif command -v code >/dev/null 2>&1; then
              export VISUAL="code --wait"
            fi
          fi
          unset _has_gui
        fi

        if [[ -n "$SSH_CONNECTION" ]]; then
          _tty=$(tty)
          [[ $_tty == /dev/* && "$GPG_TTY" != "$_tty" ]] && export GPG_TTY=$_tty
          unset _tty
        fi

        export DVM_DIR="$HOME/.dvm"
        [[ -f "$DVM_DIR/dvm.sh" ]] && source "$DVM_DIR/dvm.sh"
        [[ -f "$DVM_DIR/bash_completion" ]] && source "$DVM_DIR/bash_completion"

        shell_secrets="${config.sops.secrets."shell-secrets".path}"
        if [[ -f "$shell_secrets" ]]; then
          secret_mode=$(stat -c '%a' "$shell_secrets" 2>/dev/null)
          if [[ -z "$secret_mode" ]]; then
            secret_mode=$(stat -f '%Lp' "$shell_secrets" 2>/dev/null)
            secret_special=$(stat -f '%Mp' "$shell_secrets" 2>/dev/null)
          else
            secret_special=0
          fi
          if [[ ! -O "$shell_secrets" || -z "$secret_mode" || "$secret_mode" != "600" || "$secret_special" != "0" ]]; then
            echo "error: shell-secrets must be owned by the current user with mode 0600: $shell_secrets" >&2
          else
            source "$shell_secrets"
          fi
        fi

        ${ghTokenInit "interactive"}
      '';

      envExtra = ''
        [[ -f "$HOME/.cargo/env" ]] && . "$HOME/.cargo/env"

        if [[ -o login ]]; then
          unset _hm_gh_nix_fallback
          ${ghTokenInit "early"}
        fi
      '';

      profileExtra = ''
        typeset -U path

        export VOLTA_HOME="$HOME/.volta"
        export VOLTA_FEATURE_PNPM=1

        path=(
          "$HOME/bin"
          "$HOME/.local/bin"
          "$VOLTA_HOME/bin"
          $path
        )

        export PATH

        # Source matching regular files, including symlinks to regular files; N allows no matches.
        if [[ -d "$HOME/.zprofile.d" ]]; then
          for profile_script in "$HOME/.zprofile.d"/*.zsh(N-.:o); do
            [[ -r "$profile_script" ]] && source "$profile_script"
          done
          unset profile_script
        fi
      '';

      loginExtra = lib.mkAfter ''
        if [[ ! -o interactive ]]; then
          ${ghTokenInit "login"}
        fi
        unset _hm_gh_nix_fallback
      '';
    };
  };
}
