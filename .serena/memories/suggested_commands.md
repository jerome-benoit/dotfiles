# Suggested Commands

## Home Manager Operations

| Command | Description                                                                  |
| ------- | ---------------------------------------------------------------------------- |
| `hm`    | Apply home-manager changes (default alias, preserves current specialisation) |
| `hmw`   | Switch to work specialisation (from an active specialisation)                |
| `hmp`   | Switch to personal specialisation (from an active specialisation)            |

From the base configuration, use `make switch SPEC=work` or `make switch SPEC=personal`.

`hm`, `hmw` and `hmp` use `_hm_switch` for transient private configuration.
The wrapper passes `--impure` to both `nh` and the underlying Nix command.

### Ollama user service (Linux)

See the `ollama.nix` section of `modules_reference` for activation rules and
service settings.

Before the first activation on a Linux host with the user service enabled,
stop any existing Ollama server through its manager. Use
`~/bin/ollama-serve.sh --stop` only if that local launcher started it.
Home Manager starts the generated unit via `sd-switch`; it does not migrate
models or preserve a custom launcher's settings.

```bash
systemctl --user status ollama.service
journalctl --user -u ollama.service -f
systemctl --user restart ollama.service
```

Check the configured listen address before connecting from another host.
Ollama does not authenticate clients. Match each client's context budget to
the server and model.

The service follows the user manager's lifetime. Continuous operation without
login requires host-managed lingering; Home Manager does not enable it here.

## Bootstrap and secrets

See the repository README for setup and secret handling. Use `make help` for
the available targets.

## Formatting

| Command                     | Description                         |
| --------------------------- | ----------------------------------- |
| `nix fmt`                   | Format all .nix files (uses nixfmt) |
| `nix fmt path/to/file.nix`  | Format specific file                |
| `nix fmt path/to/directory` | Format all .nix files in directory  |

## Validation & Testing

See [Validation](../../README.md#validation) for full and focused check commands.
Add `--show-trace` to diagnose evaluation failures. Use `nix flake show` to list
outputs and `nix flake metadata` to inspect inputs.

### Check coverage

`checks/default.nix` defines the shared checks:

| Checks                            | Coverage                                                                                             |
| --------------------------------- | ---------------------------------------------------------------------------------------------------- |
| `formatting`, `statix`, `deadnix` | Nix formatting, anti-patterns and unused code                                                        |
| `symlinks`                        | Broken symlinks and traversal errors in compatible Home Manager outputs; real filesystem regressions |
| `secrets`, `email`                | Secret lifecycle and account/credential consumers                                                    |
| `consumers`                       | Literal shell arguments, terminal key dispatch, Treesitter/textobjects and real Pyright attachment   |
| `hermes-agent`                    | Generated configuration, plugin paths and service ordering                                           |
| `caveman`                         | Generated integrations, installation ownership and native/shrink hooks                               |
| `development`, `opencode-desktop` | Development-module activation, Ollama service platform/disable boundaries and Desktop CLI staging    |
| `gpu`, `ci-contract`              | GPU selection and CI contracts                                                                       |

`flake.nix` adds Home Manager builds for the selected platform: personal and
`almalinux` on `x86_64-linux`, work on `aarch64-darwin`. It also adds the selected
`prime-agent` package. CI runs Linux and Darwin separately; a local invocation does
not build the other platform's configurations.

### Focused integration checks

The checks use generated configurations. Scenario definitions live in
`checks/secrets-integration.py`, `checks/consumer-{shells,terminals}.py`,
`checks/consumer-editors.lua`, `checks/hermes-agent.nix` and `checks/caveman*.py`.
Synthetic ordering checks do not certify native activation or login behavior.

### Pure and private evaluation

Pure evaluation uses the placeholder identity in `secrets/default.nix`; the focused
checks above do not require decryption. Home Manager check names use that placeholder
identity unless private configuration is supplied.

For raw `--impure` evaluation, follow the README's
[inspection and cleanup procedure](../../README.md#private-configuration-and-credentials).

## Dependency Management

| Command                    | Description             |
| -------------------------- | ----------------------- |
| `nix flake update`         | Update all flake inputs |
| `nix flake update <input>` | Update the named input  |

## Maintenance

| Command                  | Description                                                         |
| ------------------------ | ------------------------------------------------------------------- |
| `nh clean all --keep 3`  | Keep at least three generations per profile, then collect the store |
| `nix-collect-garbage -d` | Delete old generations of affected profiles, then collect the store |
| `nix store gc`           | Garbage collect unreferenced store paths                            |
| `nix store optimise`     | Deduplicate store paths                                             |

## Debugging

For the impure examples, first prepare the private configuration as
[described in the README](../../README.md#private-configuration-and-credentials).
The GPU wrapper runs before `--dry-run` takes effect. AMD KFD capture may need
to fetch or build the pinned Python first.

| Command                                                                                                | Description                                         |
| ------------------------------------------------------------------------------------------------------ | --------------------------------------------------- |
| `nix repl --option pure-eval true .`                                                                   | Explore flake outputs without private configuration |
| `./scripts/gpu-env.sh nix eval --impure ".#homeConfigurations.$(whoami).config.home.packages"`         | Evaluate expression                                 |
| `./scripts/gpu-env.sh nix build --impure ".#homeConfigurations.$(whoami).activationPackage" --dry-run` | Dry-run build                                       |
