# Experiment bookmarks and megamerge

Keep accepted configuration on `main`. Each `exp/<name>` bookmark owns one
independently adoptable experiment, including its configuration and documentation.
`megamerge` combines `main` with the experiments selected for personal use and
can be pushed to the personal repository for use on other machines.
Existing `orion/gui-*` bookmarks are preserved alternatives, not an instruction
to merge every available bookmark.

Make ordinary fixes and input updates on `main`, and experiment changes on their
own branch. Keep the integration merge limited to combining its parents and
resolving their conflicts. A feature developed above that merge would depend on
all its experiments. Move completed work to its owning bookmark explicitly;
creating a new child commit does not advance a bookmark automatically.

## Compose and refresh

For the current COSMIC trial, create the local composition with:

```sh
jj new main exp/cosmic-rules -m "merge: integrate nixconf experiments"
jj bookmark set megamerge -r @
jj new
```

The working copy is then an empty child of the integration merge. With one
experiment based on `main`, the explicit `main` parent is redundant; retaining it
makes the intended composition visible. Add other independent experiment heads
only when choosing to use them together.

After advancing `main` or the experiment bookmark, refresh the existing merge
instead of adding layers of merges:

```sh
jj rebase -s 'roots(main..exp/cosmic-rules)' -d main
jj rebase -r megamerge -d main -d exp/cosmic-rules
jj new megamerge
```

This example assumes the COSMIC experiment still has unlanded commits. For more
experiments, update each selected branch and list each intended parent. A merge
records commit parents; it does not subscribe to future bookmark advances.
Review conflicts and `jj diff -r megamerge` after changing parents so
old integration-only edits do not preserve a removed experiment accidentally.

## Publish the personal composition

Push the base, experiment and composition bookmarks explicitly:

```sh
jj git push --remote origin --bookmark main --bookmark exp/cosmic-rules --bookmark megamerge
```

Use `jj git push` so the existing sign-on-push policy remains in effect. Publishing
`megamerge` does not adopt its experiments into `main`. After fetching on another
machine, track the bookmarks needed there and work from a child of `megamerge`.
Rebased bookmarks can be updated through normal `jj git push`; if the remote has
changed since the last fetch, fetch and review those changes first.

The former repository-local `git.private-commits` rule for `local/*` bookmarks
and `private:` descriptions blocked this workflow. In clones that still have
that rule, remove it with `jj config unset --repo git.private-commits`. No
replacement push restriction is needed for the personal composition.

## Adopt, remove, and apply

Adopt only the chosen experiment's commits into `main`, then remove that branch
from the local composition. Never promote the integration merge itself. To stop
using an experiment, omit it from the composition; keep its bookmark if it is
still useful as a recoverable alternative.

Use a separate `main` revision for baseline checks and the local composition for
integration checks. When deployment is separately authorized, use the local
`megamerge` composition or its published remote bookmark to include the selected
experiments. A remote flake URL pointing at `main` selects only the base
configuration. Bookmark changes and pushes alone do not activate NixOS or Home
Manager configuration.
