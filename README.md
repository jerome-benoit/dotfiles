# Home Manager Configuration

Nix flakes configuration for Generic Linux and macOS.

## Installation

Install Git, Make, and Nix with `nix-command` and `flakes` enabled. Ensure Bash
is on `PATH`. Bootstrap from a login configured for the current platform.
Install the SOPS age identity with permissions `0600` at the activation path:
`~/.config/sops/age/keys.txt`
by default on Linux, or `~/Library/Application Support/sops/age/keys.txt` on
macOS. If SOPS in the shell looks elsewhere, set `SOPS_AGE_KEY_FILE` to that
same file. The shell's `$XDG_CONFIG_HOME` does not set the activation path.

On macOS desktop, activation links the incoming `~/.Brewfile` before running
`brew bundle cleanup --global --force` if Homebrew is installed. Before
activating, review the file `--global` will select after linking, including
its trust declarations. Cleanup removes unlisted dependencies without
confirmation and can revoke trust not declared in that file.

```bash
git clone <repository-url> ~/.nix
cd ~/.nix

# Bootstrap
make bootstrap SPEC=work     # or SPEC=personal
```

Restart your shell.

## Usage

### Home Manager

```bash
# Apply changes (preserves current specialisation)
hm

# Switch specialisation (from an active specialisation)
hmw  # work
hmp  # personal

# Or via Makefile
make switch SPEC=work
```

### Agent of Empires plugins

The default AoE package includes the latest featured versions attested by its
pinned AoE revision, for the current platform. To select a subset, set
`modules.development.aoe.plugins = [ "agent-of-empires.github" ];` in Home
Manager. `null` selects all supported entries; `[]` selects none.

Package-managed plugins are read-only and do not receive capabilities by default.
Review the plugin and its tree hash with `aoe plugin info <id>`, then set that
hash in `modules.development.aoe.pluginGrants."<id>"`. If a manual installation
masks the Nix copy, review the repository and revision in the
[plugin pins](home-manager/modules/development/pins/aoe-plugins.json) and use
that entry's `treeHash`. Reapprove a changed tree explicitly. The hash attests
the source tree, not the workers or dependencies provided by the Nix package.
The package supplies the default executables.
Explicit overrides, such as Board's ACP Node setting or FreeBuf's `AOE_BIN`,
can select executables outside the package.
Apply the generation and restart the AoE daemon to load changes. Changing the
selection or grants updates the catalog without recompiling AoE.
Existing manual installations take precedence over a package-managed plugin
with the same ID. An incompatible manual installation can hide the Nix version;
check `aoe plugin list` for the diagnostic. Removing the manual copy reveals
the Nix version and keeps the plugin's settings and enabled state. Disable
the plugin first if you want it to stay off after the switch. Configure
credentials and companion agent extensions separately.
Reminders is packaged for Apple Silicon and requires macOS 14 (Sonoma) or later
and permission to access Reminders.

### Private configuration and credentials

Managed via [SOPS](https://github.com/getsops/sops). Impure Nix evaluation reads decrypted private configuration; sops-nix decrypts runtime credentials.

```bash
make decrypt-private  # Inspect private configuration with raw impure Nix commands
make decrypt          # Decrypt both files for a manual edit or inspection
make encrypt          # Re-encrypt; requires both decrypted JSON files
make edit-private     # Edit private configuration interactively via SOPS
make edit-credentials # Edit runtime credentials interactively via SOPS
make clean            # Remove local plaintext and temporary files; see recovery warning below
```

Prefer `make edit-private` or `make edit-credentials` for changes. Interactive
SOPS edits replace ciphertext only after successful encryption. For a manual
edit, start with `make decrypt`, then run `make encrypt` before `make clean`.
`make decrypt-private` is for inspection only: it does not produce the credentials
JSON that `make encrypt` also needs.

For raw evaluation, run `make decrypt-private` from the checkout root and set
`NIX_PRIVATE_CONFIG_FILE="$PWD/secrets/private.dec.json"` on the `nix` command
with `--impure`. Without an override, the loader reads
`$HOME/.nix/secrets/private.dec.json`.

If you already edited `secrets/private.dec.json` after `make decrypt-private`,
leave it in place and run `make edit-private`. In the SOPS editor, use the local
file to merge your changes without creating another plaintext copy. Avoid editor
swap files, backups, or persistent history. Run `make clean` only after SOPS
successfully saves the changes to ciphertext.

`make build`, `make switch`, `make bootstrap`, and `make encrypt-gpg` decrypt private
configuration for the duration of the command. They refuse to run while
`secrets/private.dec.json` exists. Clean up after manual inspection before using
these targets.

After an interruption such as `SIGKILL`, first verify that the secrets manager,
the editor, and all supervised processes from that operation have stopped. If
`secrets/.secrets.lock` remains, remove it with `rmdir secrets/.secrets.lock` only
after confirming it is the stale, empty lock directory.

- If `make encrypt` was interrupted and both edited JSON files remain, retry
  `make encrypt`. It restores the previous ciphertext pair if needed before
  encrypting the edits again. If one JSON is missing, keep the remaining JSON
  and securely preserve the installed and staged ciphertext before running any
  recovery target. Leave the journal and its backups in place. Either
  interactive edit target can restore the old ciphertext pair before opening
  SOPS. Merge the preserved edits through the matching interactive target.
- After an interrupted interactive edit, check that edit's `sops-editor-*`
  workspace and staged ciphertext under `secrets/` for unpublished changes.
  Merge any recovered changes through `make edit-private` or
  `make edit-credentials` before deleting the workspace or running `make clean`.
  The cleanup target does not inspect the editor workspace.

Run `make clean` only after preserving the edits or deciding to discard them.
It attempts to restore the previous ciphertext pair if a transaction is
pending, but can still delete plaintext and staged files if recovery fails.

### Email

**Work** prefers `work`, `piment-noir`, then `gmail`, and sets `work` as the
default. **Personal** excludes `work` and sets `piment-noir` as the default.

| Account       | Service                         | Backend            | Authentication    |
| ------------- | ------------------------------- | ------------------ | ----------------- |
| `piment-noir` | OVHcloud Mail                   | IMAP/SMTP over TLS | Password (SOPS)   |
| `work`        | Microsoft 365 (Exchange Online) | Microsoft Graph    | OAuth 2.0 (Ortie) |
| `gmail`       | Gmail                           | Gmail API          | OAuth 2.0 (Ortie) |

After activation, use the commands for the accounts and Ortie aliases enabled
in the active Himalaya configuration:

```bash
ortie auth get -a msgraph          # Authorize Microsoft 365
ortie auth get -a gmail            # Authorize Gmail
himalaya envelope list -a gmail   # List Gmail messages
```

Tokens use the unlocked system keyring and refresh on demand. The Google project must enable Gmail API; in Testing, Gmail refresh tokens expire after seven days. Microsoft tenant policy may require administrator consent.

### GPG keypair

Subkeys and passphrase are bundled at `secrets/gpg/keypair.tar.gz.age`, encrypted to the recipient derived from the selected age identity. The export script selects `AGE_KEY`, then `SOPS_AGE_KEY_FILE`, then the platform's default SOPS age identity path. It does not read `.sops.yaml`. Home Manager activation decrypts the bundle with the identity at `sops.age.keyFile`. Export using that configured identity for machines that must import the bundle.

```bash
make encrypt-gpg      # Export from a trusted machine; then commit the bundle
```

Export requires `gpg`, `age`, `age-keygen`, and `tar` on `PATH`. The local GPG
keyring must contain the selected secret key and a usable encryption subkey.
Use `jq` with `make encrypt-gpg` to read `identity.gpg.fingerprint` from the
transient private configuration. If no fingerprint is read, the script falls
back to Git's `user.signingkey`.
To select a key explicitly without decrypting the SOPS configuration, run
`./scripts/encrypt-gpg-bundle.sh <fingerprint-or-keyid>` from the checkout.
Verify that the selected key's full primary fingerprint matches the configured
`identity.gpg.fingerprint` before exporting, including when you pass an explicit
key selector or use the `user.signingkey` fallback.

The Home Manager generation retains the encrypted bundle if it is present, GPG bootstrap is enabled, and the fingerprint is not a placeholder.
After committing an added or replaced bundle, run `make switch` from the
checkout containing the commit. If you use a specialisation, select it
explicitly with `SPEC=work` or `SPEC=personal`.

Recovery requires the repository and identities that can decrypt the SOPS secrets and the GPG bundle. The GPG primary key is not in the bundle; back it up separately offline.

GPG bundle exports replace the previous bundle only after successful encryption and verification.
Bundle passphrases preserve leading and trailing whitespace.

After an abrupt stop during export or import, wait for the processes to stop.
Identify the operation's temporary directory by its owner, creation time and
files such as `gpg-secret.asc`, `gpg-passphrase.txt` or `bundle.tar.gz`; there is
no fixed directory name. Remove only confirmed leftovers. An export can also
leave an encrypted stage at `secrets/gpg/.keypair.tar.gz.age.tmp.*`.
`make clean` does not remove these files.

### Formatting

```bash
nix fmt              # Format all .nix files
nix fmt file.nix     # Format specific file
```

### Validation

```bash
nix flake check --no-build  # Evaluate flake outputs without building the checks
nix flake check             # Evaluate and build checks for the current platform
```

Both commands use placeholder private configuration by default and require no
decryption. Use `make build` to build Home Manager with your real private configuration.

The examples below target an `x86_64-linux` builder. These checks use disposable
secrets and do not activate your environment, download models, or run GPU inference.
Use your system's check outputs on other platforms.

```bash
nix build .#checks.x86_64-linux.secrets
nix build .#checks.x86_64-linux.consumers
nix build .#checks.x86_64-linux.hermes-agent
nix build .#checks.x86_64-linux.caveman
```

### Maintenance

```bash
nix flake update     # Update inputs
nh clean all --keep 3 --optimise
```
