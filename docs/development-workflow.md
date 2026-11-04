# Experiment bookmarks and local integration

Keep accepted configuration on `main`. Each `exp/<name>` bookmark owns one
independently adoptable experiment, including its configuration and documentation.
`local/integration` combines `main` with the experiments selected for local use.
Existing `orion/gui-*` bookmarks are preserved alternatives, not an instruction
to merge every available bookmark.

Make ordinary fixes and input updates on `main`, and experiment changes on their
own branch. Keep the integration merge limited to combining its parents and
resolving their conflicts. A feature developed above that merge would depend on
all its experiments. Move completed work to its owning bookmark explicitly;
creating a new child commit does not advance a bookmark automatically.

## Protect the local merge

Configure this once per clone; repository-local Jujutsu settings are not tracked
by Git. Preserve any existing private-commit policy when extending it:

```sh
jj config set --repo git.private-commits 'bookmarks(glob:"local/*") | description(glob:"private:*")'
```

The bookmark pattern protects local integration heads. The description pattern
also protects older integration commits after a bookmark moves. Jujutsu refuses
to push a private commit or its descendants. Use `jj git push` for publication
so both this rule and the existing sign-on-push policy apply; do not bypass them
with direct Git pushes or `--allow-private`.

## Compose and refresh

For the current COSMIC trial, create the local composition with:

```sh
jj new main exp/cosmic-rules -m "private: integrate nixconf experiments"
jj bookmark set local/integration -r @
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
jj rebase -r local/integration -d main -d exp/cosmic-rules
jj new local/integration
```

This example assumes the COSMIC experiment still has unlanded commits. For more
experiments, update each selected branch and list each intended parent. A merge
records commit parents; it does not subscribe to future bookmark advances.
Review conflicts and `jj diff -r local/integration` after changing parents so
old integration-only edits do not preserve a removed experiment accidentally.

## Adopt, remove, and apply

Adopt only the chosen experiment's commits into `main`, then remove that branch
from the local composition. Never promote the integration merge itself. To stop
using an experiment, omit it from the composition; keep its bookmark if it is
still useful as a recoverable alternative.

Use a separate `main` revision for baseline checks and the local composition for
integration checks. When deployment is separately authorized, the local checkout
contains the selected experiments; a remote flake URL pointing at `main` does
not. Reconstruct the selected composition and configure the local push guard in
each clone that will use it. Bookmark changes alone do not activate NixOS or
Home Manager configuration.
