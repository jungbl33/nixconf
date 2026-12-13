# Input update reviews

At 04:00 every day in Asia/Seoul, the T3 task in the existing Nixconf
conversation reviews the inputs, adopts verified updates in the local
repository, reviews their affected docs and checks, and then checks the rest
of the repository for stale material. The repository review also runs when
inputs are unchanged or a candidate is held.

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

Evaluate all four hosts, including NixOS and Home Manager assertions and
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

## Review the rest of the repository

Review the remaining tracked documentation, configurations, scripts, examples,
and checks against their current owners and callers. Look for broken
references, superseded procedures or defaults, retired features, temporary
workarounds whose ADR revisit or removal triggers are met, tests that freeze
private implementation details without guarding behavior, and tests or stub
harnesses that have grown disproportionate to the risk they guard.

Check the shared tree and selected composition against the
[adoption and merge policy](development-workflow.md#adopt-remove-and-apply).
Confirm that new main commits stand on their own and that an adopted default
includes its declaration, documentation and relevant checks. Flag defaults
already adopted for shared use that still live only on experimental topics.
Check that the selected topics start at main and that the merge contains only
necessary resolutions. Report discrepancies with their commits or files. Keep unrelated
topic promotion or history repair in its own change.

Read the shared tree separately. Flag trial and rollout narratives, one-time
status or verification reports, superseded workarounds, and version or cache
snapshots that can be read from the flake. Retain reasons, constraints, and
procedures that still matter to someone using, maintaining, or recovering the
configuration. Apply this pass even when the input lock does not change.

Report verified unrelated findings with file paths and evidence, and limit
daily review edits to verified drift or regressions rather than speculative
defensive expansion. Leave unrelated edits for their own changes.

In the existing conversation, report the adoption or hold decision, important
input and runtime changes, cache or manual installer gaps, the revisions kept,
checks run, and any material areas still unverified. Distinguish static and
fixture evidence from results that require a GUI, account, VM, or restart.

The scheduled task can update local commits and bookmarks. Publishing and
system activation require separate authorization. Keep `stateVersion`,
credentials, and provider enrollment under their existing ownership.
