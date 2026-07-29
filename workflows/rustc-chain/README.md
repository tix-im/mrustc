# rustc-chain workflow

Upgrades mrustc until it directly compiles a requested Rust release. The name
is historical: a worker may use successive Rust releases as compatibility
milestones when that makes a large language change tractable, but each
milestone is compiled directly by the current mrustc. A rustc produced at one
milestone is never the compiler input for the next. The requested package
always starts from mrustc and the requested source.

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
       develop-target -> development-gate -> review-target -> review-gate
         -> package-target -> report -> finalize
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
- **development-gate** rejects a missing, stale, dirty, wrong-target, or
  non-direct proof before the reviewer is dispatched. It also requires the
  proved rustc, cargo, smoke sample, and matching-stdlib hello binary to exist.
- **review-target** runs an independent Opus acceptance pass over the committed
  compiler diff, direct-build logs, proof, aliases, and Nix dependency graph.
  It treats any predecessor rustc, chained package, or official stage0 in the
  requested package path as blocking, repairs findings, and re-proves a clean
  commit before approval.
- **review-gate** checks the machine-readable review against the branch and
  proof commits, evaluates the underscore target alias, and rejects any
  `rustc-<version>-chained` or 1.90 toolchain derivation in its recursive
  inputs.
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

The default development and research worker is
`opencode#gpt-5.6-sol` through provider OAuth. The mandatory independent
reviewer is `claude-code#opus`.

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

- `CXX="sccache c++"` for mrustc itself;
- a `ccache` compatibility command that decodes mrustc response files before
  sending the emitted C compilation to sccache;
- CMake compiler launchers backed by sccache for LLVM;
- `SCCACHE_BASEDIRS` rooted at the stable linked worktree.

LLVM's CMake build uses all worker cores independently of minicargo's
conservative single-job default. Override it with `RUSTC_CHAIN_LLVM_JOBS`;
override minicargo separately with `RUSTC_CHAIN_MINICARGO_JOBS`.

`RUSTC_WRAPPER` is deliberately unset: sccache does not implement mrustc's
compiler interface, and Rust build scripts invoke the wrapper for compiler
capability probes.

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
| `review-report.md` | independent acceptance findings and verification |
| `review-report.json` | machine-readable review verdict bound to a commit |
| `stage-logs/` | immutable import/fixup logs |
| `gcroots/` | packaged direct stage0 environments |
| `final-report.md` | mechanical workflow outcome |
