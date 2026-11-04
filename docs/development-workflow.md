# Working with megamerge

`main` is a complete configuration that can be used from that commit alone.
Its documentation covers the configuration it includes. Prepare and validate
changes on their topics, then carry the finished result and its applicable
documentation into `main`.

Use `megamerge` to develop and compose selected personal work across machines.
Keep the composition procedure, automation details, and provisional notes on
their owning topics. Historical [Orion GUI comparisons](orion-gui-variants.md),
the October 2026 Orion browser/input rollout logs
([orion-session-browser.md](orion-session-browser.md),
[orion-default-browser.md](orion-default-browser.md),
[orion-remote-input.md](orion-remote-input.md)), and the
[code locality trial review](code-locality-review.md) are kept here.

The existing merge has change ID `mlnyurqqulwu` (`ml`). Its direct parents are
the selected topic tips. Start each topic directly from `main` and keep it
linear. When work shares an experimental prerequisite, keep it on one topic
until the common change is ready to enter `main`. Then start separate topics
for work that can be selected independently.

## What belongs in the merge

Aim for an `(empty)` merge in routine use. An empty merge already contains the
automatically combined changes from its parents. [Jujutsu FAQ](https://docs.jj-vcs.dev/latest/faq/#why-are-most-merge-commits-marked-as-empty)

- Put changes that make sense on their own in the owning topic. For example,
  a Fastmail plugin bump belongs on `exp/fastmail`.
- Keep the smallest resolution needed by the selected combination in `ml`.
  If one topic moves a file and another edits the old path, carrying that edit
  to the new path can be part of resolving the merge.
- If the same repair keeps coming back, fix the affected topics or land the
  finished common change in `main` and rebase the selected topics onto it.

Before publishing, use `jj diff -r ml` to check which selected parents require
each remaining adjustment. Use `jj diff --types -r ml` to locate textual
conflicts. A clean path can still need an adjustment when the parents interact.
Use the diff and the parent graph to justify structural changes.

## Finish a change

Work from an empty child of `ml`. Commit completed work by topic and leave the
working-copy commit `@` empty at handoff. For one completed change, commit it and
move it below the integration merge with the configured alias:

```sh
jj commit -m "Describe the completed change"
jj stack @-
```

`stack` inserts the selected change after `trunk()` and before the closest merge.
`stage` selects all nonempty descendants of that merge, so use it when they are
all ready. If a change depends on an experiment, put it after that experiment
and before `ml`, retaining its actual prerequisite. Check the resulting graph
and that `@` is empty.

## Compose and refresh

After `trunk()` advances, replay the selected linear topics on the new
`main` and retain their tips as the parents of the existing `ml`. For a
targeted refresh, rebase only the selected work. The configured `jj restack`
alias covers all mutable roots, including work outside the personal
composition.

Review `jj diff -r ml` after refreshing the parents. Keep only the resolutions
needed by the current selection.

## Publish the personal composition

Publish the existing merge bookmark `push-mlnyurqqulwu` as the shared reference
for all personal environments. Reuse the same change ID (`mlnyurqqulwu`) each
time to update that bookmark. On another machine, fetch it and start from an
empty child of `push-mlnyurqqulwu@origin`.

- **From Orion without the user's forwarded 1Password SSH agent:** Orion's
  `origin` remote uses HTTPS (`https://github.com/jungbl33/nixconf.git`) via
  `gh auth git-credential`. Agents may push **only** the temporary integration
  bookmark `push-mlnyurqqulwu` unsigned with a one-command override:

  ```sh
  jj git push --bookmark push-mlnyurqqulwu --config 'revsets.git-sign-on-push=none()'
  ```

- **Publishing `main` (human-only, always signed):** Keep `revsets.git-sign-on-push`
  strict and never push `main` from an unattended agent. Because `jj git push`
  only evaluates `git-sign-on-push` against commits not yet reachable from any
  remote bookmark on `origin`, a local `main` commit that already rode along on
  an unsigned `push-mlnyurqqulwu` push is skipped by bare
  `jj git push --bookmark main`. Publish `main` with `jj push-main` (from a
  session with the 1Password SSH agent) so `main@origin..main` is signed before
  `main` advances.
- **System activation (`nh os switch`):** Remains human-owned on every NixOS
  host (for `vega`, an agent may invoke `ssh root@vega nh os switch` only on
  demand while a human-approved forwarded 1Password SSH agent is active; never
  grant unattended Orion-to-`vega` root keys). User-level Home Manager
  standalone switches on `grimoire` may be executed by an agent on request.
  With `exp/nh-os-flake` selected in `megamerge`, `profiles/baseline.nix` sets
  `NH_OS_FLAKE=github:jungbl33/nixconf/push-mlnyurqqulwu` across all NixOS
  hosts (leaving `NH_FLAKE=/home/jungblee/nixconf` intact for local tooling
  such as `doctor.nu` and `host-setup fastmail`), so plain `nh os switch`
  activates the published composition directly. Pass `nh os switch .` (or
  `~/nixconf`) to test a local checkout, or `nh os switch --refresh` to bypass
  Nix's 1-hour `tarball-ttl` cache immediately after a push.

## Adopt, remove, and apply

Land a change in `main` when all three conditions hold.

- It belongs in the shared configuration or its maintenance. A decision to
  keep a feature as an everyday default is grounds to adopt it once the evidence
  covers its impact. Keep personal choices and work still being evaluated on
  their own topics.
- Its scope stands on the current `main`. Land any shared prerequisites
  before their dependents.
- Evidence covers the behavior it changes. Check a documentation change
  against the workflow it describes, exercise a tool through its normal
  entry point, and require relevant runtime evidence for behavior such as
  boot, login, or service recovery.

Each commit on `main` must leave a complete, independently usable
configuration. Verify every commit on its own tree, including intermediate
commits in a topic being adopted. Fix known regressions before landing. If
a series only works as a unit, combine its steps into one commit or make
each intermediate state valid first. Fold temporary trial settings and
reversals into the final implementation before promotion.

Separate change rationale from code rationale across commits, comments, and
documentation:

- **Commit messages (why the change was made):** record the transition
  context—what problem or goal triggered the change, the primary evidence or
  root cause, alternatives considered and why this trade-off was chosen, and
  any verification boundaries or runtime preconditions.
- **Code comments (why the code is written this way):** state timeless,
  present-tense invariants at the point of maintenance—external constraints,
  non-obvious contracts, escaping, ordering, or version traps, and what breaks
  if the code is simplified or removed. Do not narrate diffs ("previously X,
  now Y"), repeat syntax, or record rollout history in comments.
- **Living docs and ADRs:** document current behavior, maintenance reasons,
  procedures for configuring, using, or recovering the feature, and lasting
  decisions with their revisit conditions. Keep rollout narratives, one-time
  verification reports, and status snapshots in the owning topic or change
  history. Read exact versions and store paths from the selected flake.

Choose the smallest independently useful change. Before refactoring an apparent
seam, check whether it is a genuine co-change invariant or coincidental
similarity, and weigh change frequency, coupling direction, and hidden priority
costs rather than refactoring for visual uniformity. Resolve ordering by actual
dependencies, with recurring conflicts as a reason to prioritize ready shared
work. Promote finished commits in sequence. Rebase the remaining selected
topics on the new `main` and drop parents whose work is already included.
Check the shared base and the personal composition after the change. To stop
using an experiment, omit it from the composition and clean up dormant
workspaces and already-promoted bookmarks; retain a bookmark only when it
remains a useful unverified or recoverable alternative.

Keep each change to Doctor or a check with the configuration or input that
changes its expectations. Fix a shared diagnostic regression on `main` and
rebase the affected topics. Run the relevant checks against each changed
revision and the combined tree. A passing run on the combined tree cannot
stand in for a failing topic or baseline check.

Use a separate `main` revision for baseline checks and the local composition for
integration checks. When deployment is separately authorized, use the local
`megamerge` composition or its published remote bookmark to include the selected
experiments. A remote flake URL pointing at `main` selects only the base
configuration. Bookmark changes and pushes alone do not activate NixOS or Home
Manager configuration.

## Risk-proportional tests, reviews, and extraction

Apply the [risk-based evidence budget](04_evolution_and_evidence.md) instead of
maximizing test and defense rigor uniformly across the repository.

- **Spend test and defense budget on high-risk boundaries.** Network and
  firewall exposure, secret encryption and recovery keys, unattended remote boot
  or keyring unlock, and upstream patch or bundle compatibility warrant negative
  tests, failure injection, and real protocol or build-time checks.
- **Keep low-risk areas thin.** Desktop theming, read-only diagnostics,
  infrequently run manual `host-setup-*` scripts, and straightforward
  declarative options should rely on Nix evaluation, ShellCheck, and minimal
  critical-path or live verification. Avoid defensive state machines, large
  shell-stub simulators, and declarative mirror tests that restate module
  options and create change friction without preventing serious failures.
- **Break review-and-test inflation loops.** During `$code-locality` or
  `$prune-tests` passes, prefer simplifying the design or documenting an
  accepted degradation over adding rare-edge defenses and matching simulators in
  low-risk code. When a masked or brittle check is found, first decide whether
  the behavior warrants automated coverage under the risk budget; delete it
  rather than rewriting it into a larger parser or harness when it does not.
  Stop review rounds once real bugs and high-risk structural defects converge.
- **Extract to an external flake only across a stable, independent boundary.**
  Move a component out of `nixconf` only when it is a durable, reusable tool
  with an independent external protocol or API (such as Niri IPC or Fastmail
  JMAP / Noctalia plugin interfaces) and minimal lockstep coupling to `nixconf`
  internals such as `doctor.nu` or private schemas. Keep temporary upstream
  workarounds and host-coupled glue inside `nixconf` with explicit ADR revisit
  or removal triggers instead of relocating complexity across repositories.
