# rustc-chain workflow

Advances the mrustc bootstrap chain one version frontier per run. Development
happens in a persistent linked worktree and `x.py` build directory; Nix
packaging happens once, only after the mutable compiler has passed.

## Submit

```sh
tix workflows submit /home/poelzi/Projects/mrustc/mrustc/workflows/rustc-chain/default.nix \
  -- --source-repo=/home/poelzi/Projects/mrustc/mrustc \
  --target-version=1.91.1
```

The registry, workflow, dev helper, and packaging expression must be committed
before submission. Nix flake evaluation against a branch does not see
uncommitted files.

## Shape

```text
prepare -ASCENT_NEEDED-> design-ascent -> develop-frontier
   `------ASCENT_READY--------------------^

develop-frontier -> package-frontier -> write-report -> finalize-chain
```

- **prepare** validates the branch and registry, finds or creates a stable
  linked worktree, and preserves the branch-scoped development cache.
- **design-ascent** runs only when the requested target is beyond the registry.
  A dispatch manager spawns the requested researcher harness and model.
- **develop-frontier** uses Tix's `worker-devshell`: Tix realizes
  `devShells.rustc-chain` and captures its environment once, then a small
  manager spawns the requested coding harness/model inside it. The worker runs
  `rustc-chain-dev build` repeatedly. Compiler objects, extracted release
  source, and the `x.py` build directory survive every edit and resubmission.
- **package-frontier** requires `dev-proof.json` to match the committed branch
  head. It imports that exact developed prefix into one small Nix derivation,
  runs `autoPatchelf` against the declared runtime closure, validates with
  `LD_LIBRARY_PATH` removed, and creates the stage gcroot. It does not compile
  rustc again.
- **write-report / finalize-chain** mechanically report ground truth and sync
  metadata.

There is no `nix build -> guess -> nix build` development loop. An immutable
package failure ends the run with its log. On resubmission, the coding worker
reuses the mutable build tree, fixes the observed difference, reproves the
branch head, and only then permits one more package attempt.

The generated `rustc-<version>-chained` flake packages remain available for
separate reproducibility builds. They are not used as the development driver
or as an automatic retry mechanism.

## Mutable Driver

Inside the prepared chain devshell:

```sh
rustc-chain-dev plan
rustc-chain-dev build
rustc-chain-dev prove
rustc-chain-dev status
```

`build` selects the first un-packaged registry entry at or before the requested
target. It uses a valid predecessor gcroot when available. If the
mrustc-produced chain root is missing, it builds that root incrementally in the
feature worktree before compiling the frontier. `prove` is run after the final
commit so the immutable packager can reject stale or no-action workers.

Compiler work shares Tixim's per-project cache. The workflow carries
`TIX_PROJECT_CACHE_DIR` into the coding worker, pins `SCCACHE_DIR` beneath it,
and enables both Rust's `RUSTC_WRAPPER` and rustc bootstrap's
`build.ccache = "sccache"` hook. This caches Rust and LLVM C/C++ compilation
across frontier children and resubmissions. Each build also sets
`SCCACHE_BASEDIRS` to normalize the version-specific extracted source root,
allowing unchanged LLVM C/C++ sources to reuse entries across frontier
directories. The default project-cache ceiling is 50 GiB and can be overridden
with `SCCACHE_CACHE_SIZE`. Stage logs include before/after
`sccache --show-stats` output.

## State

All mutable state is under the source repository's git-excluded
`.tix/<branch>/` directory:

| path | purpose |
|---|---|
| `chain-state.json` | packaged and mutable stage status |
| `worktree-path` | stable linked feature worktree |
| `dev/` | persistent root/frontier compiler build trees |
| `dev-logs/` | complete mutable build logs |
| `dev-plan.json` | current one-version frontier |
| `dev-proof.json` | passing compiler proof bound to a branch commit |
| `dev-notes.md` | coding worker diagnosis and changes |
| `stage-logs/` | the one immutable package attempt |
| `gcroots/` | realized chain toolchains |
| `final-report.md` | mechanical run outcome |
