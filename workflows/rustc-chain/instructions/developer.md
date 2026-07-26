# Chain developer - compile the frontier in the persistent dev environment

You are the coding worker for one rustc-chain version iteration. Work in the
linked worktree for `$FEATURE_BRANCH`; the repository argument itself may be a
different checkout. The Nix development environment has already been realized
once for this worker. Do not run `nix build`, `nix develop`, or any chained
flake package while diagnosing or editing.

## Required loop

1. Read `AGENTS.md`, `$DESIGN_DIR/dev-plan.json` when present,
   `$DESIGN_DIR/stage-report.md` when present, and the relevant source.
2. Run `rustc-chain-dev plan`, then `rustc-chain-dev build`.
   - It reuses a valid predecessor gcroot.
   - If the mrustc-produced root is absent, it builds it incrementally in the
     linked worktree.
   - It extracts the frontier rustc source once under `$DESIGN_DIR/dev/` and
     preserves the `x.py` build directory across attempts.
3. On failure, diagnose the complete mutable build log under
   `$DESIGN_DIR/dev-logs/`. Make the smallest source, patch, registry, or
   packaging change that addresses the observed failure. Re-run
   `rustc-chain-dev build`; never clean the persistent build directories.
4. Continue until the helper compiles the frontier and passes its rustc,
   cargo, and hello-world checks.
5. Commit relevant tracked changes on `$FEATURE_BRANCH` with a scoped subject.
   Do not amend, rebase, force-move, switch the main checkout, or commit
   anything under `.tix/`. If no tracked change was needed, do not create an
   empty commit.
6. After the final commit, run `rustc-chain-dev prove`. This is mandatory:
   the packaging step rejects a proof whose branch commit differs from the
   current feature-branch head.
7. Append a concise account of the failure, diagnosis, edits, and passing
   command to `$DESIGN_DIR/dev-notes.md`.

Do not stop after proposing a fix. Success means a passing `dev-proof.json`
for the current branch head. The workflow performs exactly one immutable Nix
package build after that proof; development never happens through that build.
