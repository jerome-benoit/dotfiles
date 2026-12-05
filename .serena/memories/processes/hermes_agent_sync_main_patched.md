# Historical Process: Sync `hermes-agent/main-patched`

## Status

The active flake follows `github:NousResearch/hermes-agent` directly.
Do not resynchronize or repin the historical fork during routine lock updates.
The procedure below applies only if the project explicitly switches back to a fork.

## Historical Repositories

- Fork: `github:jerome-benoit/hermes-agent`, branch `main-patched`.
- Upstream: `github:NousResearch/hermes-agent`, branch `main`.

## Rules

- Work in a temporary clone separate from the dotfiles checkout.
- Record the old remote fork SHA before rewriting; use it only as the exact push lease.
- Do not update the flake input until the pushed fork remote has been fetched and verified.
- Do not commit or push dotfiles unless explicitly requested.
- Do not encode current SHAs, dates, narHashes, or a fixed ahead-count in this memory; derive them during each sync.

## Sync Procedure

1. Check the dotfiles worktree status and preserve existing changes.
2. Clone the fork, add and fetch upstream, and fetch `origin/main-patched`.
3. Record:
   - old fork remote SHA: `origin/main-patched`
   - new upstream SHA: `upstream/main`
   - current fork-only commits: `git log --oneline --reverse upstream/main..origin/main-patched`
4. Decide which fork-only commits to keep:
   - keep temporary patches that are still not upstream
   - drop commits that became empty, upstreamed, or obsolete
   - if the set is ambiguous, stop and inspect before pushing
5. Rebuild from fresh `upstream/main` and cherry-pick kept commits in original order.
6. Verify before push:
   - clean status
   - `upstream/main` is an ancestor of the rebuilt branch
   - expected fork-only commits only
   - relevant lock/package invariants for any preserved npm/Nix patch
   - do not run a full/slow build by default; only run a targeted build when explicitly requested or when the patch itself changes build logic in a way git/lock checks cannot validate
7. Verify that `git remote get-url origin` and every URL from
   `git remote get-url --push --all origin` point to `jerome-benoit/hermes-agent`.
   Push only to that fork:
   `git push --force-with-lease=refs/heads/main-patched:<old_remote_sha> origin HEAD:refs/heads/main-patched`.
8. Fetch `refs/heads/main-patched` from the verified fork and check that
   `FETCH_HEAD` equals local `HEAD`. Record the verified SHA.
9. In dotfiles, declare `github:jerome-benoit/hermes-agent/main-patched` in
   `flake.nix` before running `nix flake update hermes-agent`. In `flake.lock`,
   follow the root’s `hermes-agent` input to its node. Check that `original`
   selects the fork owner, repository and `main-patched` ref, and that `locked`
   has the same owner and repository and the verified SHA.
10. Clean up the temp clone. If a build was explicitly requested, run it before cleanup.

## If All Fork Patches Drop

Keep or restore `github:NousResearch/hermes-agent` in `flake.nix` instead of
keeping an empty fork branch. If migrating away from the fork, change the
declaration before updating the lock and verify the upstream owner, repository
and selected revision.
