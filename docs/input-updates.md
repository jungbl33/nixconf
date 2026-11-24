# Input update reviews

Review input updates against the committed configuration. Use a candidate lock
to evaluate and compare the changes before adopting it.

## Make and evaluate a candidate

Read the repository instructions and inspect `jj status` and the intended
revision first. Preserve other work. Generate a candidate outside the tracked
source tree:

```sh
repo=$PWD
review_dir=$(mktemp -d)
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
release notes and source for relevant changes. A fixed tag stays fixed unless a separately reviewed tag change is justified. Keep external
packages' own dependency graph when it is needed to reuse their binary cache.

Evaluate all four hosts, including NixOS and Home Manager assertions and
warnings. Check the selected package versions, generated configuration, and
only the existing lightweight fixtures affected by the update. Pay particular
attention to Orion's T3 native browser, public Connect build settings,
Codex-only provider policy, libsecret/keyring API, and activity-export schema.
Check the workstations' Niri, Noctalia, and theme interfaces as well.

Query the configured binary caches for exact selected store paths with Nix.
Distinguish cached upstream implementations, local wrapper/configuration
derivations, unavailable substitutes, and manually supplied licensed sources.
Do not start a broad system build to discover a cache miss. A dry run can reveal
the closure cost; cache metadata and evaluation do not prove runtime success.

Report changed input and application versions, material fixes/security changes,
per-host risks, failed checks, cache gaps, and a clear recommendation to adopt or
hold. Identify checks still needing deployment, a real GUI/account, a VM, or a
reboot. Keep review work separate from applying the chosen configuration.

When adopting an update, review the affected documentation, examples, and
checks in the same change. Keep current behavior, operational constraints, and
recovery procedures. Remove superseded steps and one-time status or verification
reports. Read exact versions and store paths from the selected flake.
