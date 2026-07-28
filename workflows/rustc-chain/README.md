# rustc-chain workflow

Upgrades mrustc until it directly compiles a requested Rust release. The name
is historical: ordinary ascent does not build rustc 1.91 with 1.90, then 1.92
with 1.91. It starts with the requested source and fixes mrustc at the first
actual compatibility failure.

## Submit

```sh
tix workflows submit /home/poelzi/Projects/mrustc/mrustc/workflows/rustc-chain/default.nix \
  -- --source-repo=/home/poelzi/Projects/mrustc/mrustc \
  --target-version=1.97.1
```

The registry, workflow, direct package expression, and target scaffolding must
be committed before submission. Branch-backed flake evaluation does not see
uncommitted tracked files.

## Shape

```text
direct-ascent parent
  `- direct-target child subgraph
       prepare -ASCENT_NEEDED-> design-ascent -> develop-target
          `------ASCENT_READY---------------------^
       develop-target -> package-target -> report -> finalize
  `- verify and publish result
```

- **prepare** validates the branch and target registry, creates or reuses one
  stable linked worktree, migrates obsolete official-chain state, and preserves
  all direct-build caches.
- **design-ascent** runs only when the requested target is absent from the
  committed registry. A researcher records the official source checksum and
  compatibility plan; it does not design a predecessor compiler chain.
- **develop-target** enters `devShells.rustc-chain` once. The coding worker
  repeatedly runs `rustc-chain-dev build`, which drives mrustc/minicargo
  directly against the requested release source. `.obj/`, extracted source,
  `output-<version>/`, `run_rustc/output-<version>/`, and sccache survive edits
  and resubmissions.
- **package-target** requires a clean-commit-bound proof. It imports the proven
  mrustc-built rustc, cargo, rlibs, and HIR files into one small Nix derivation,
  applies runtime fixups, and runs the same direct-stage0 smoke gate outside
  the development shell. It does not compile rustc again.
- **verify** publishes only an exact-version stage0 that can compile the
  version-appropriate no-core program. Development also requires that stage0
  rebuild enough matching libstd to compile and run `Hello, world!`.

The explicitly named `rustc-<version>-chained` packages are retained as a
separate bootstrap experiment. They are not dependencies of `1_97_1`,
`latest`, `default`, or this workflow.

## Mutable Driver

Inside the prepared development shell:

```sh
rustc-chain-dev plan
rustc-chain-dev build
rustc-chain-dev prove
rustc-chain-dev status
```

`build` uses the target release archive pinned in `chain-versions.nix`, but all
compilation is mutable and incremental in the feature worktree. `prove` is
allowed only on a clean worktree and binds the passing stage0 to the branch
commit consumed by the packager.

## Caches

The worker inherits Tixim's project cache. `SCCACHE_DIR` lives under
`TIX_PROJECT_CACHE_DIR`, with a 50 GiB default ceiling. The shell supplies:

- `RUSTC_WRAPPER` for Cargo-driven Rust compilation;
- `CXX="sccache c++"` for mrustc itself;
- a `ccache` compatibility command backed by sccache for mrustc-emitted C;
- `SCCACHE_BASEDIRS` rooted at the stable linked worktree.

The full before/after statistics are written to the direct target's mutable
build log. Override the ceiling with `SCCACHE_CACHE_SIZE`.

## State

All mutable state remains under the repository's git-excluded
`.tix/<branch>/` directory:

| path | purpose |
|---|---|
| `chain-state.json` | direct target status and package ground truth |
| `pre-direct-chain-state.json` | preserved state from the obsolete official compiler chain |
| `worktree-path` | stable linked feature worktree |
| `dev/` | persistent HOME/TMP and fallback cache state |
| `dev-logs/` | complete mutable direct-build logs |
| `dev-plan.json` | requested direct target and pinned source |
| `dev-proof.json` | passing stage0 proof bound to a clean branch commit |
| `dev-notes.md` | coding worker diagnosis and changes |
| `stage-logs/` | immutable import/fixup logs |
| `gcroots/` | packaged direct stage0 environments |
| `final-report.md` | mechanical workflow outcome |
