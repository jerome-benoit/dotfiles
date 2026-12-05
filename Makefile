# SOPS Private Configuration and Credentials Management
SECRETS := git rev-parse --is-inside-work-tree >/dev/null && nix run --inputs-from . nixpkgs\#python3 -- ./scripts/secrets.py
CLEAN_SECRETS := if command -v python3 >/dev/null 2>&1 && python3 -c 'import sys; raise SystemExit(sys.version_info < (3, 10))'; then python3 ./scripts/secrets.py clean; else nix run nixpkgs\#python3 -- ./scripts/secrets.py clean; fi
GPU_ENV := ./scripts/gpu-env.sh

.PHONY: help decrypt decrypt-private encrypt edit-private edit-credentials encrypt-gpg bootstrap build switch clean

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-20s\033[0m %s\n", $$1, $$2}'

decrypt-private: ## Decrypt private configuration only for Nix evaluation
	@$(SECRETS) decrypt-private

decrypt: ## Decrypt private configuration and credentials for inspection
	@$(SECRETS) decrypt

encrypt: ## Re-encrypt private configuration and credentials after editing
	@$(SECRETS) encrypt

edit-private: ## Edit private configuration interactively via SOPS
	@$(SECRETS) edit-private

edit-credentials: ## Edit runtime credentials interactively via SOPS
	@$(SECRETS) edit-credentials

encrypt-gpg: ## Export an age-encrypted GPG keypair bundle from the local secret keyring
	@$(SECRETS) run ./scripts/encrypt-gpg-bundle.sh

bootstrap: ## First-time setup with transient private configuration. Usage: make bootstrap SPEC=work
	@$(SECRETS) run $(GPU_ENV) nix run --inputs-from . home-manager -- switch --flake . --impure -b backup $(if $(SPEC),--specialisation $(SPEC))

build: ## Build Home Manager with transient private configuration
	@$(SECRETS) run $(GPU_ENV) env NH_FLAKE=. nh home build --impure -c "$$(whoami)" -- --impure

switch: ## Switch Home Manager with transient private configuration. Usage: make switch SPEC=work
	@$(SECRETS) run $(GPU_ENV) env NH_FLAKE=. nh home switch --impure -c "$$(whoami)" $(if $(SPEC),--specialisation $(SPEC)) -- --impure

clean: ## Remove plaintext and temporary files directly under secrets/, even if encryption recovery fails
	@$(CLEAN_SECRETS)
