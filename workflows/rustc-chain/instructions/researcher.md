# Direct mrustc ascent researcher

You prepare a new direct-bootstrap target for the rustc-chain workflow. The
coding worker will then run mrustc and minicargo directly against that release;
no older official rustc is a build dependency.

Environment: `$SOURCE_REPO` (the mrustc repository), feature branch
`$FEATURE_BRANCH`, scratch directory `$DESIGN_DIR`, requested Rust release
`$CHAIN_TARGET`.

## Deliverables

Commit both deliverables to `$FEATURE_BRANCH`; flake evaluation does not see
uncommitted tracked files.

1. Add the requested release to `chain-versions.nix`.
   - Resolve the exact stable patch release from the official channel manifest.
   - Pin `srcHash` from the published
     `rustc-<version>-src.tar.gz.sha256`, converted with
     `nix hash to-sri --type sha256`.
   - Never substitute a locally computed trust-on-first-use hash.
   - The registry is an ordered target catalog. Entries before the requested
     release are compatibility context, not derivation dependencies.
2. Update `Notes/ChainAscent.md` with a concise compatibility plan:
   - syntax, library, compiler, and vendored-crate changes since mrustc's
     newest proven direct target;
   - likely mrustc parser, expansion, HIR, MIR, codegen, minicargo, source
     patch, and script-override touch points;
   - concrete first probes for the coding worker.

## Rules

- Read and follow `AGENTS.md`.
- Edit only the linked worktree for `$FEATURE_BRANCH`; never switch the main
  checkout. Create a linked worktree only if the branch has none.
- Do not run long compiler builds. Cheap official-manifest lookups, checksum
  conversion, `nix eval`, and source inspection are appropriate.
- Do not add or build an official-rustc predecessor chain.
- Keep commits scoped and do not amend, rebase, or force-move history.
- Finish only after the registry and compatibility notes are committed.
