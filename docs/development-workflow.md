# Working with megamerge

`main` is the shared base. Personal changes can be used and refined across
machines through `megamerge`. Move a change into `main` once it is sufficiently
polished and suitable for the shared configuration. Each `exp/<name>` bookmark
owns an independently adoptable experiment, including its documentation. Include
the experiments and Orion GUI alternatives selected for everyday use.

The existing merge has change ID `mlnyurqqulwu` (`ml`). Its direct parents are
the selected topic tips. Start each topic directly from `main` and keep it
linear. When work shares an experimental prerequisite, keep it on one topic
until the common change is ready to enter `main`. Then start separate topics
for work that can be selected independently.

## What belongs in the merge

Aim for an `(empty)` merge in routine use. An empty merge already contains the
automatically combined changes from its parents. [Jujutsu FAQ](https://docs.jj-vcs.dev/latest/faq/#why-are-most-merge-commits-marked-as-empty)

- Put changes that make sense on their own in the owning topic. For example,
  a Rex version bump belongs on `exp/rex`.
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

Land a change in `main` when all three conditions hold.

- It solves a lasting need of the shared configuration or its maintenance.
  Keep personal choices and provisional experiments on their own topics.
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
each intermediate state valid first.

Choose the smallest independently useful change. Resolve ordering by actual
dependencies, with recurring conflicts as a reason to prioritize ready shared
work. Promote finished commits in sequence. Rebase the remaining selected
topics on the new `main` and drop parents whose work is already included.
Check the shared base and the personal composition after the change. To stop
using an experiment, omit it from the composition and keep its bookmark if it
is still useful as a recoverable alternative.

Use a separate `main` revision for baseline checks and the local composition for
integration checks. When deployment is separately authorized, use the local
`megamerge` composition or its published remote bookmark to include the selected
experiments. A remote flake URL pointing at `main` selects only the base
configuration. Bookmark changes and pushes alone do not activate NixOS or Home
Manager configuration.
