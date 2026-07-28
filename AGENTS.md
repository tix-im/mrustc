# mrustc Agent Operating Rules

Project-specific rules for agents (workflow workers, assistants) operating in
this repository.

## Non-negotiable rules

1. **Never reference specific workflow run ids or HIDs** (`wf-<a>-<b>-<hex>`,
   run UUIDs, `changes/NNNN`) in instructions, notes, comments, or commit
   messages. Describe past incidents anonymously ("a past run …"): ids rot,
   teach the reader nothing, and bloat prompts with archaeology.

2. **`.tix/` is workflow scratch.** It is hidden via `.git/info/exclude` and
   must never be committed. Design docs, run state, and reports live there;
   source-of-truth documentation lives in `Notes/` or `README.md`.

3. **No history rewrites without a safety ref.** Before any reset/rebase or
   force-move of a shared branch, create `<branch>.pre-reset` (or
   `.pre-cleanup`) pointing at the old tip. `upgrade-rust.pre-cleanup` and
   `upgrade-rust2.pre-reset` preserve the pre-consolidation history.

4. **Commit before expecting nix to see your change.** Flake evaluation via
   `git+file://` reads only committed, tracked files — an uncommitted edit is
   invisible to `nix build`/`nix eval` on a branch ref.

## Nix specifics

- Version packages use quoted attribute selectors: `nix build '.#"1.97.1"'`.
  Do NOT write `.#packages.<system>."1.97.1"` — `nix build` auto-prefixes
  `packages.<system>` and rejects the duplicated path.
- `chain-versions.nix` is the release-source registry for direct mrustc ascent
  and the separate explicitly named chain experiments. The workflow selects
  its requested target directly; earlier entries are not build dependencies.
  Extend it only with hashes taken from the published `.sha256` files on
  static.rust-lang.org.
- Chained-build fix patches go under `chain-patches/<version>/` (see the
  README there). Minimal, one concern per patch.
- Chain stages (`rustc-<v>-chained`, `rustc-1.90.0-toolchain`) are flake
  *packages*, deliberately not *checks*: each is a multi-hour build and
  `nix flake check` must stay usable.

## Workflow

- The direct mrustc upgrade is driven by the `rustc-chain` workflow
  (`workflows/rustc-chain/`), submitted via
  `tix workflows submit <repo>/workflows/rustc-chain/default.nix`.
  Its state files (`chain-state.json`, `stage-report.md`, `fix-notes.md`)
  live in the run's `.tix/<slug>/` design folder.
