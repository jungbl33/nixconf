# Input update reviews

Every three days, the T3 task in the existing Nixconf conversation checks a
candidate input lock and reports whether to adopt it. The task does not advance
bookmarks, edit the accepted lock, push, or activate a system. Apply selected
updates through the [megamerge workflow](development-workflow.md) for use
across personal environments. Promote updates that are ready for the shared
configuration into `main`. Keep experiment-specific input changes with the
experiment that uses them.

## Make and evaluate a candidate

Read the repository instructions and inspect `jj status` and the intended
revision first. Preserve other work. On the installed Nix 2.34.9, a candidate
can be generated outside the tracked source tree:

```sh
repo=/home/jungblee/nixconf
review_dir=$(mktemp -d "$repo/.direnv/input-review.XXXXXXXX")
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
Codex-only provider policy, libsecret/keyring API, and activity-export schema;
and the workstations' Niri/Noctalia/theme interfaces. If the composition includes
Turing's coursework topic, check the matching VirtualBox kernel modules and
the Cisco installer requirement.

Query the configured binary caches for exact selected store paths with Nix.
Distinguish cached upstream implementations, local wrapper/configuration
derivations, unavailable substitutes, and manually supplied licensed sources.
Do not start a broad system build to discover a cache miss. A dry run can reveal
the closure cost; cache metadata and evaluation do not prove runtime success.

Report changed input and application versions, material fixes/security changes,
per-host risks, failed checks, cache gaps, and a clear recommendation to adopt or
hold. Identify checks still needing deployment, a real GUI/account, a VM, or a
reboot. Do not change `stateVersion`, enroll secrets, change providers, access
account credentials, operate services/timers, deploy, or push during a periodic
review. The review is technical automation; it must not create SecondBrain task
state or bypass the activity collector's generated-message exclusion.
