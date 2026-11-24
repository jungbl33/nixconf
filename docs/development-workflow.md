# Working with megamerge

`main` is the shared base. Personal changes can be used and refined across
machines through `megamerge`. Move a change into `main` once it is sufficiently
polished and suitable for the shared configuration. Each `exp/<name>` bookmark
owns an independently adoptable experiment, including its documentation. Include
the experiments and Orion GUI alternatives selected for everyday use.

The existing merge has change ID `mlnyurqqulwu` (`ml`). Its direct parents are
the selected topic tips. Independent topics branch directly from `main`.
When separately selectable topics need the same change that is still being
refined for personal use, branch them from a single prerequisite commit based
on `main`. Move that prerequisite into `main` once it is ready for the shared
configuration.

## What belongs in the merge

Aim for an `(empty)` merge in routine use. An empty merge already contains the
automatically combined changes from its parents. [Jujutsu FAQ](https://docs.jj-vcs.dev/latest/faq/#why-are-most-merge-commits-marked-as-empty)

- Put changes that make sense on their own in the owning topic. For example,
  a Rex version bump belongs on `exp/rex`.
- Keep the smallest resolution needed by the selected combination in `ml`.
  If one topic moves a file and another edits the old path, carrying that edit
  to the new path can be part of resolving the merge.
- If the same repair keeps coming back, fix the affected topics or align them
  on a shared prerequisite. Keep their actual dependencies visible so each
  topic can be selected and reviewed at the right scope.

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

`exp/inspect` is an independently selectable evaluated-configuration view for
the existing `nix-inspect` TUI; see [inspection](inspection.md). It does not
require the source-locality experiment or change any host configuration.

`exp/bootvine` is an independently owned workstation boot-console trial selected
for personal use. See [Bootvine](bootvine.md) for cache availability and the
remaining boot/login checks; inclusion does not prove a cached binary is available.

After `trunk()` advances, `jj restack` rebases mutable roots onto it and
simplifies redundant parents. The alias covers all mutable roots, including
branches outside the personal composition. For a targeted refresh, rebase the
selected work and update the affected parents of the existing `ml`. Review
`jj diff -r ml` after changing the selection so old conflict resolutions do
not preserve a removed experiment accidentally.

The locality trial moves workstation Home implementations to `home/desktop/`
and app implementations to `home/apps/`; the concrete user and persona choose
`home/common.nix` and `home/workstation.nix`. When composing it with the
independently based COSMIC trial, resolve the optional window-rule include in
`home/desktop/niri.nix`. Keep both previous `session.nix` and the removed role
Home path absent. Pass `niriWindowRules` through the persona's scoped Home
arguments; do not restore removed Home factories. The Rex trial's host arguments
and service declaration stay in the Orion manifest. These are integration
resolutions, not adoption of either trial into the locality branch.

`exp/t3-operations` is the independent Orion runtime/access trial. Add it as
another parent when selecting this trial for personal use. It owns the broker
removal, Doctor changes and packaging fix. See [the runbook](t3-operations.md).
Applying this trial requires separate approval.

## Publish the personal composition

Publish the existing merge itself, subject to the configured signing policy:

```sh
jj git push -c ml
```

The generated bookmark `push-mlnyurqqulwu` is the shared reference for all
personal environments. Reuse the same change ID each time to update that
bookmark. On another machine, fetch it and start from an empty child of
`push-mlnyurqqulwu@origin`.

The former repository-local `git.private-commits` rule for `local/*` bookmarks
and `private:` descriptions blocked this workflow. In clones that still have
that rule, remove it with `jj config unset --repo git.private-commits`. No
replacement push restriction is needed for the personal composition.

## Adopt, remove, and apply

Promote the chosen finished commits into `main`. Refresh `ml` on the new base
and omit any parent whose work is now included through `main`. To stop using
an experiment, omit it from the composition and keep its bookmark if it is
still useful as a recoverable alternative.

Use a separate `main` revision for baseline checks and the local composition for
integration checks. When deployment is separately authorized, use the local
`megamerge` composition or its published remote bookmark to include the selected
experiments. A remote flake URL pointing at `main` selects only the base
configuration. Bookmark changes and pushes alone do not activate NixOS or Home
Manager configuration.
