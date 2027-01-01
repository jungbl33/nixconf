# Input update reviews

At 04:00 every day in Asia/Seoul, the T3 task in the existing Nixconf
conversation reviews flake inputs, adopts verified updates in the local
repository, and checks only the docs, configs, and lightweight fixtures
affected by those updates. When inputs are unchanged or a candidate is held,
report that status and stop instead of scanning unrelated repository surfaces.
Global repository audits run separately on the explicit architectural, incident,
or periodic triggers in [04_evolution_and_evidence.md](04_evolution_and_evidence.md).

## Make and evaluate a candidate

Read the repository instructions and inspect `jj status` and the intended
revision first. Preserve other work. A candidate can be generated outside the
tracked source tree:

```sh
repo=/home/jungblee/nixconf
review_dir=$(mktemp -d "${TMPDIR:-/tmp}/nixconf-input-review.XXXXXXXX")
nix flake update --flake "$repo" --output-lock-file "$review_dir/flake.lock"
nix eval --json --reference-lock-file "$review_dir/flake.lock" \
  --no-write-lock-file "$repo#nixosConfigurations.orion.config.system.nixos.version"
```

Use the same `--reference-lock-file` and `--no-write-lock-file` options for every
candidate evaluation and build dry run. Otherwise a command checks the accepted
lock instead. Compare the source state and lock hashes before and after review;
if source changes concurrently, rerun the affected checks or leave the result
inconclusive. These options do not redirect an explicit `builtins.readFile
./flake.lock`; inspect any such consumers before relying on candidate evaluation.
Temporary review directories may be removed after the report.

## Decide whether to adopt

Compare root inputs and their dependency locks, then inspect the upstream
release notes and source for relevant changes. A fixed tag stays fixed unless a separately reviewed tag change is justified.
Keep external packages' own dependency graph when it is needed to reuse their
binary cache.

Evaluate all five NixOS hosts (plus standalone `grimoire`), including NixOS and Hjem assertions and
warnings. Check the selected package versions, generated configuration, and
only the existing lightweight fixtures affected by the update. Pay particular
attention to Orion's T3 native browser, Connect build settings, declared
provider policy, libsecret/keyring API, and Rex login server. Check the
workstations' Niri, Noctalia, theme, and Zen Browser wrapper interfaces, along
with fleet-wide Tailscale HTTPS and `host-setup` contracts. When a selected
topic enables out-of-tree kernel modules or manually supplied installers, check
kernel compatibility and manual source requirements.

Query the configured binary caches for exact selected store paths with Nix.
Distinguish cached upstream implementations, local wrapper/configuration
derivations, unavailable substitutes, and manually supplied licensed sources.
Do not start a broad system build to discover a cache miss. A dry run can reveal
the closure cost; cache metadata and evaluation do not prove runtime success.

## Adopt verified changes

Adopt the verified candidate when material changes are understood, affected
checks pass, and the work can be done without disturbing concurrent changes.
For an independently safe subset, evaluate the resulting lock before adoption.
Record blockers and keep the accepted revision for anything unresolved.

Use the [megamerge workflow](development-workflow.md). Land shared input
updates on `main` and keep experimental dependencies with their owning topic.
Evaluate the shared and selected trees with their own locks. Rebase the selected
topics, preserve any required merge resolutions, and leave a clean working-copy
commit. Keep both trees usable at every committed step.

Review the affected docs, examples, tests, and diagnostics against the new
inputs. Correct verified drift in the owning commit, then rerun affected
checks against the exact revision to be kept. Keep regression coverage
proportional to the
[risk budget](development-workflow.md#risk-proportional-tests-reviews-and-extraction)
instead of expanding defensive harnesses during routine updates.

## Scope boundary for daily vs. global audits

Limit daily 04:00 runs to the inputs that changed and their directly affected
declarations, docs, examples, and lightweight checks (using `--dry-run` first so
Orion never compiles uncached workstation packages just to run an unrelated check).
Do not launch an unrelated whole-repository sweep when `flake.lock` did not
change.

Reserve broader repository sweeps — checking untouched docs for stale
narratives, checking ADR revisit/removal triggers across unrelated subsystems,
and pruning disproportionate tests or stub harnesses — for explicit global
audits triggered by [04_evolution_and_evidence.md](04_evolution_and_evidence.md)
(structural/security-boundary changes, major multi-consumer bumps, incidents,
or scheduled periodic reviews). When adopting updates on `main` or selected
topics, still verify against the
[adoption and merge policy](development-workflow.md#adopt-remove-and-apply)
that touched `main` commits stand on their own and that the megamerge contains
only necessary resolutions.

In the existing conversation, report the adoption or hold decision, important
input and runtime changes, cache or manual installer gaps, the revisions kept,
checks run, and any material areas still unverified. Distinguish static and
fixture evidence from results that require a GUI, account, VM, or restart.

The scheduled task can update local commits and bookmarks and, once verified
checks pass, publish the personal integration bookmark `push-mlnyurqqulwu`
unsigned over HTTPS (`jj git push --bookmark push-mlnyurqqulwu --config
'revsets.git-sign-on-push=none()'`). Publishing `main` (signed via
`jj push-main`) and all system activation (`nh os switch`) remain
human-owned. Keep `stateVersion`, credentials, and provider enrollment under
their existing ownership.
