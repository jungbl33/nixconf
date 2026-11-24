# nixconf

Personal NixOS configurations for four machines. The Windows host `ritchie`
is an external tailnet peer rather than a NixOS configuration.

| Host | Nixpkgs / Home Manager | Deployment |
| --- | --- | --- |
| `orion` | 26.05 / 26.05 | Headless remote server |
| `neumann` | unstable / master | Intel/NVIDIA Niri + Noctalia desktop |
| `torvalds` | unstable / master | Niri + Noctalia workstation; optional four-session desktop matrix |
| `turing` | unstable / master | GX701GX Niri + Noctalia workstation |

All four hosts select `pkgs.linuxPackages_latest` from their own pinned Nixpkgs.
This follows the latest stable kernel series, including future series changes;
it is not a permanent 7.x pin. Orion keeps its stable NixOS package set. Kernel
and matching NVIDIA/VirtualBox module changes take effect after an approved
deployment and reboot.

## Architecture

The repository uses explicit host manifests, one exact persona role, and
concrete host capabilities:

- `flake.nix` owns input versions, channel pairing, external module binding,
  host construction, and whole-system checks.
- `hosts/<name>/default.nix` is an auditable bill of materials. Hardware facts,
  deployment history, host policy, and enabled capabilities remain visible there.
- `users/jungblee/default.nix` atomically provides the system account and the
  shared Home Manager environment for the channel selected by its host. Codex
  and Claude Code are installed here for every host from Numtide's pinned agent
  package set. BB and Herdr are Orion-only evaluation capabilities. Orion's
  host-local T3 capsule separately owns its persistent user service.
- `roles/jungblee-workstation/` is Jungblee's exact graphical persona, not a
  generic workstation interface. It pairs the NixOS and Home Manager session
  and explicitly selects Niri, Noctalia, Stylix, Zen, Obsidian, Zed, the
  1Password signer, and Orion access without exposing their private assembly.
- `hosts/torvalds/fingerprint.nix` owns the host's biometric authority. It uses
  the role's Noctalia lockscreen but remains a separate Torvalds selection.
- `hosts/torvalds/desktop-matrix.nix` is an opt-in boot specialisation for
  comparing Niri/Hyprland with Noctalia/DMS. It cannot change Neumann, Turing,
  or Torvalds' ordinary Niri + Noctalia recovery generation.
- `profiles/workstation/{gaming,package-search}.nix` are the shared
  unstable-workstation policies selected by Neumann, Torvalds, and Turing.
  Torvalds' and Turing's `memory.nix` and `power.nix` modules remain host-local
  because hardware, firmware, storage, and power behavior are independent
  change axes. Neumann keeps its discovered physical swap and does not inherit a
  laptop tuning policy without hardware-specific evidence.
- `profiles/baseline.nix` is the common operator baseline. All hosts explicitly
  select `profiles/nix-ld.nix`; the SSH daemon policy is selected by Orion alone.

Only an explicit import activates configuration. There is no filesystem scan,
module catalogue, global input injection, implicit channel repinning, or generic
host/feature DSL.

The [design handbook](docs/README.md) defines the decision method, while
[accepted ADRs](docs/adr/README.md) record this repository's concrete choices
and the evidence that should reopen them. Evaluated configuration and runtime
observation remain the authority for current mechanical facts.

Use the existing `nix-inspect` TUI with the focused [inspection view](docs/inspection.md)
to browse one host's merged settings, package names, or actual option definitions:

```sh
./inspect
```

Keep provisional changes on separate experiment bookmarks and combine selected
experiments in a local integration merge. See the
[Jujutsu workflow](docs/development-workflow.md) for editing, updating, and
publishing that personal composition.

### Feature-local configuration

The shared layout keeps configuration choices in the host and Home manifests
and collects implementation details by feature. See
[ADR 0020](docs/adr/0020-trial-feature-local-configuration.md) for the decision
and the [file review](docs/code-locality-review.md) for the original experiment.

Start with the manifest for the scope you want to change:

| Question | Starting point |
| --- | --- |
| Which capabilities does a machine select? | `hosts/<name>/default.nix` |
| Which interactive tools are shared by all machines? | `home/common.nix` |
| Which desktop applications and integrations are selected? | `home/workstation.nix` |
| Where are Ghostty's settings, service and theme connection? | `home/apps/ghostty.nix` |
| Where are local Zed and remote language settings? | `home/apps/zed/desktop.nix` and `home/apps/zed/base.nix` |
| Where are compositor behavior and shell startup? | `home/desktop/niri.nix` and `noctalia.nix` |
| Where are Orion's persistent capabilities? | `hosts/orion/t3/`, `activity-capture/`, `secondbrain/`, and `grok-bot.nix` |
| Where are package sources and validation selected? | `flake.nix` and `checks/default.nix` |

App modules keep their package selection, settings and integration together.
Small installation-only choices remain directly visible in the manifests.
The shared and graphical selections are `home/common.nix` and
`home/workstation.nix`; app implementations live in `home/apps/`, and compositor
and shell integration in `home/desktop/`. The account and persona keep their
selection authority. See the [Home layout](home/README.md) for the base/desktop
entry contracts and this change's navigation tradeoff.
Common palette generation, toolkit endpoints and shared language policy each
retain their own authority. File order is not an execution schedule; existing
module merge order, service dependencies and template indices remain significant.

Use Nix's evaluated lists when you need the complete installation set, including
packages added by `programs.*.enable`:

```sh
nix eval --json .#nixosConfigurations.torvalds.config.home-manager.users.jungblee.home.packages --apply 'packages: map (p: p.name) packages'
nix eval --json .#nixosConfigurations.torvalds.config.environment.systemPackages --apply 'packages: map (p: p.name) packages'
```

These are declared package lists, not evidence of activation on a running host.

### Shared workstation device services

Neumann, Torvalds, and Turing use the same NetworkManager/systemd-resolved,
Bluetooth, PipeWire/WirePlumber, UDisks2/GVfs, and fwupd configuration from
`roles/jungblee-workstation/system.nix`. NetworkManager keeps running until the
switch's restart phase, and Bluetooth controllers are enabled on boot. Disk
and file-manager integration no longer depends on GNOME or Torvalds' fingerprint
module. fwupd makes firmware updates available but does not install them
automatically.

GPU/PRIME selection, extra firmware, kernel tracks, swap, power policy, and
biometrics remain host-specific. SSH servers remain disabled on workstations;
Tailscale enrollment and account passwords remain per-machine setup, not shared
credentials. These declarations do not prove a Bluetooth adapter is detected or
a device has paired successfully on a running host.

### Browser picture-in-picture

Firefox and Zen windows with app IDs ending in `firefox` or `zen` and the title
`Picture-in-Picture` open as floating windows. This local rule belongs to the
base workstation configuration and remains enabled independently of optional
shared application exception data. Verify placement with a newly opened PiP
window after activation.

### Shared Niri keyboard workflow

Neumann, Torvalds, Turing, and the optional matrix's Niri sessions share this
keymap. `Super` selects, `Ctrl` rearranges the native layout unit, `Shift`
transfers one window, `Ctrl+Shift` moves a workspace, and `Alt` changes size.
Workspace focus always uses `J/K`; it never depends on reaching a column edge.
Use left Alt/Ctrl: the `kr104` layout reserves the right keys for Hangul/Hanja.

All keys in this table include **Super**. `1..9,0` means workspace indices
1 through 10 on the current monitor, not permanent workspace identities.

| Keys | Action |
| --- | --- |
| `H/L` | Focus the left/right column, or floating window in that direction |
| `J/K` | Focus the workspace below/above |
| `U/I` | Focus the window below/above; in tabs, select the following/preceding group member |
| Arrow keys | Focus the monitor in that physical direction |
| `1..9,0` | Focus the indexed workspace |
| `Ctrl+H/L` | Reorder the column left/right, or move the floating window horizontally |
| `Ctrl+U/I` | Reorder the member down/up, or move the floating window down/up |
| `Ctrl+J/K`, `Ctrl+1..9,0` | Transfer the whole column, or floating window, to that workspace and follow |
| `Ctrl+Arrow` | Transfer the whole column, or floating window, to that monitor |
| `Shift+J/K`, `Shift+1..9,0` | Transfer only the selected window to that workspace and follow |
| `Shift+Arrow` | Transfer only the selected window to that monitor |
| `Shift+H/L` | Swap the selected member with the left/right column's active member; tiled/tabbed only |
| `Ctrl+Shift+J/K`, `Ctrl+Shift+1..9,0` | Reorder the workspace itself |
| `Ctrl+Shift+Arrow` | Transfer the workspace to that monitor |
| `Alt+H/L`, `Alt+K/J` | Decrease/increase width, decrease/increase height, in 10% steps |
| `R`, `Shift+R` | Cycle width presets forward/backward (75%, 50%) |
| `Ctrl+R` | Restore automatic height allocation; tiled/tabbed only |
| `[` / `]` | Join the adjacent column if alone, or detach the selected member toward that side |
| `T` | Toggle the column's vertical split/tab display without changing membership |
| `G`, `Shift+G` | Switch focus between tiled/floating areas; toggle the selected window's area |
| `F`, `Shift+F`, `M` | Toggle full column width, fullscreen, or ordinary window maximization |
| `C` | Center the view on the tiled column, or center the floating window's position |
| `Tab`, `Space` | Toggle overview or launcher |
| `Enter`, `E`, `B`, `Q` | Open a terminal, file manager, browser, or close the selected window |
| `S`, `,` | Toggle control center or shell settings |
| `Escape`, `Shift+Escape` | Lock, or lock and suspend (matrix DMS: power menu) |
| `Shift+/` (`?`) | Show native shortcut help |
| `Ctrl+Escape` | Toggle application shortcut inhibition; this key cannot itself be inhibited |

Recent-use navigation stays on **Alt+Tab / Alt+Shift+Tab**. **Alt+grave /
Alt+Shift+grave** limits it to the current application's windows. These four
explicit native MRU bindings replace the defaults, so Super+Shift+Tab no longer
opens an unrelated recent-window switcher. Print / Ctrl+Print / Alt+Print retain
region / screen / window capture. Device keys retain volume, brightness, and
playback control. Launches, closes, toggles, preset cycles, and captures do not
repeat while held; directional navigation, rearrangement, and size increments do.
Overview on release of Super alone remains deferred.

A group is a Niri column; browser tabs are a different object. Membership edits
and tab display do nothing to floating windows. Width is shared by a tiled
column, while height follows its split/tab allocation and application size
constraints. Maximizing/fullscreening a member of a split column can separate
it into another column; leaving that state is not a general layout undo.
Floating windows temporarily enter tiling for these states and can return on
exit. Transfers preserve floating membership. Native tools such as the MRU
switcher, screenshot UI, and launcher retain their own selection/cancel keys.

After activation, exercise both split and tabbed columns, floating windows,
workspace transfers, and a second monitor. Check Alt-based MRU, Super overview,
the inhibition escape key in a remote application, and maximization/restoration.
Generated configuration checks cannot prove keyboard ergonomics or compositor
behavior in the running session.

### Torvalds desktop matrix experiment

Torvalds uses Niri + Noctalia. The `desktop-matrix` specialisation is disabled
by default: NixOS builds every declared specialisation during a normal system
update even when it is never selected at boot, adding Hyprland and DMS to that
build.

To resume the experiment, uncomment `./desktop-matrix-specialisation.nix` in
`hosts/torvalds/default.nix`'s imports. This restores the separate boot entry and
its build dependencies. After an explicitly approved activation, reboot into
that specialisation and choose one of these sessions in Noctalia Greeter:

| Greeter session | Compositor | Desktop shell |
| --- | --- | --- |
| `Niri + Noctalia` | Niri | Noctalia |
| `Niri + DMS` | Niri | DankMaterialShell |
| `Hyprland + Noctalia` | Hyprland | Noctalia |
| `Hyprland + DMS` | Hyprland | DankMaterialShell |

The matrix does not force a Greeter default. Greeter can retain a previous
matrix choice, but its filesystem session order is not a contract and an
ordinary-generation login records the non-matrix `niri` choice. When no valid
matrix choice is shown, explicitly select `Niri + Noctalia` as the conservative
baseline. To leave the experiment or recover from a failed matrix login, reboot
into the ordinary Torvalds generation instead of the `desktop-matrix` entry.

Each launcher selects exactly one shell and then starts its compositor; the
compositor directly owns that shell. Noctalia and DMS user services, automatic
restart, UWSM session duplicates, and the Steam Gamescope session are excluded
from the matrix. `niriusd` runs only under Niri. The Noctalia community-theme
worker runs separately only for Noctalia and cannot block shell liveness.

Noctalia remains the sole global application-palette writer. DMS dynamic
application theming and Matugen are disabled, so DMS reuses the last Noctalia
projection while retaining its own mutable shell UI state. DMS/swaylock remains
password-only; Torvalds fingerprint authority is still limited to Noctalia and
Polkit.

The matrix uses these daily entry points in all four sessions:

| Key | Action |
| --- | --- |
| `Super+Enter` | Open a new Ghostty window |
| `Super+E` | Open Yazi in Ghostty |
| `Super+B` | Open Zen Browser |
| `Super+Space`, `Super+S`, `Super+,` | Open the selected shell's launcher, control center, and settings |
| `Super+Escape` | Lock through the selected shell |
| `Super+Shift+Escape` | Noctalia: ordered lock and suspend; DMS: open its power menu |
| `Super+Tab` | Niri: native overview; Hyprland: Noctalia window switcher or DMS Hypr overview |
| `Print`, `Ctrl+Print`, `Alt+Print` | Region, screen, and active-window screenshot |

Hyprland uses its native `scrolling` layout rather than `dwindle`. New windows
join a right-growing tape at 75% width, `Super+R` cycles 50% and 75%, and mouse
movement alone does not change keyboard focus. An empty-output monitor rule
automatically places an otherwise unknown external display; no dock-specific
connector name is assumed.

Niri inherits the shared keymap above. The disabled Hyprland experiment retains
its earlier native scrolling workflow; spatial shortcuts are not currently
identical between the two compositors:

| Key | Niri | Hyprland |
| --- | --- | --- |
| `Super+H/L` | Focus column | Focus column |
| `Super+K/J` | Focus workspace above/below | Focus window; cross workspace at a scrolling column edge |
| `Super+U/I` | Focus window above/below | Unbound |
| `Super+Shift+H/L` | Swap members of adjacent columns | Consume or expel window |
| `Super+Shift+K/J` | Transfer one window to the workspace above/below and follow | Reorder window; move it across workspace at an edge |
| `Super+Ctrl+H/L` | Move whole column | Swap whole column |
| `Super+Ctrl+K/J` | Move whole column across workspace | Deliberately unbound: Hyprland 0.56.2 has no atomic equivalent |
| `Super+1..0` | Focus workspace | Focus numeric workspace |
| `Super+Shift+1..0` | Transfer one window and follow | Send only the active window, without following |
| `Super+C`, `Super+R` | Center window/view; cycle width | Center column; cycle width |
| `Super+F`, `Super+Shift+F` | Maximize column; fullscreen window | Maximize active window; fullscreen window |
| `Super+G`, `Super+Shift+G` | Switch floating/tiled focus; toggle active window | Same |
| `Super+M`, `Super+Shift+M` | Ordinary window maximization; unbound | Focus next monitor; move active window and follow |
| `Super+Arrow`, `Super+Ctrl+Arrow` | Focus the directional monitor; transfer the whole column | Unbound |

Three-finger horizontal swipes move the Hyprland tape and vertical swipes
change workspaces. No four-finger approximation is installed: use `Super+Tab`
for the overview available in that session. At numeric workspace 1,
`Super+K` and `Super+Shift+K` remain clamped instead of reproducing Niri's
dynamic empty workspace above the first.

When the matrix is disabled, its contract checks the ordinary Niri/Noctalia
configuration without matrix package dependencies. When enabled, it verifies
specialisation isolation, the exact four session
launchers, single-shell startup, Hyprland scrolling semantics, portal routing,
theme ownership, and the PAM boundary. It does not prove activation, boot-menu
behavior, Greeter login, compositor compatibility, lock/suspend, screen
sharing, visual parity, or long-running stability. Test those once per
combination after activation. If Greeter exposes additional sessions, inspect
unmanaged locations such as `/usr/local/share/wayland-sessions`; Nix cannot
remove out-of-band entries.

For a first runtime pass, test one complete workflow in each combination:

1. Open Ghostty, Yazi, and Zen; open each shell panel; confirm only the selected
   shell is running.
2. Create three windows, consume two into one column, traverse and reorder the
   stack, then expel one again.
3. Cycle width, center, maximize/fullscreen, and switch between floating and
   tiled windows.
4. In Niri, focus workspaces directly with `K/J` and members with `U/I`. In
   Hyprland, cross a column edge with `K/J`. Test each session's documented
   single-window and numeric workspace transfers.
5. With a dock attached, test Niri's directional monitor keys. In Hyprland,
   focus the next monitor with `Super+M` and transfer a window with `Super+Shift+M`.
6. Exercise both three-finger directions, all three screenshot modes,
   overview, lock, and the session power action.

### Neumann migration boundary

`hosts/neumann/` translates the former `JaybinL33/noctalia-test` configuration at
commit `102f3b91` into this repository's explicit host architecture. The same
physical machine was named Neuru in that source, but its new canonical hostname
and flake identity are `neumann`. The migration retains its root/boot/swap UUIDs,
Btrfs root subvolume, Intel CPU and non-PRIME NVIDIA configuration, systemd-boot,
the 25.05 state-version history, and latest-kernel track. The existing `enp5s0`
NetworkManager profile identity is retained, but now obtains IPv4 settings via
DHCP instead of pinning the old LAN address. The old `noctalia` account
and one-off desktop/application assembly are replaced by the current Jungblee
user capsule and workstation role. This changes declarative identity; it does
not migrate or delete the old home directory, set a login password, or transfer
mutable file ownership. Those account and data steps must be inspected on the
machine before ending the existing administrator session.

The migration deliberately does not reproduce the old raw TCP/UDP game-server
allowlist or enable Steam Remote Play, LAN transfer, and dedicated-server
firewall exceptions. The source proves that those ports were open, but not
which service still needs them or which network may reach them. It also does
not recreate the old `/games` symlink or broad gaming package list without
evidence that their mutable data and applications are still in use. Add only
the smallest current service boundary after naming its consumer and trust scope.

Neumann uses Noctalia's native idle actions: lock after 10 minutes, then turn
off the display after 1 idle minute while locked and suspend after 5 idle
minutes while locked (about 15 minutes total without activity). Manual locking
also starts these shorter locked-session timers. Active idle inhibitors,
including Noctalia's caffeine mode, can postpone these actions. No separate
idle service is installed. Noctalia's mutable settings can override these
declarative defaults; inspect them if the running behavior differs.

This is a declarative migration, not deployment evidence. Before calling the
host migrated in operation, activate it on Neumann under explicit operator
approval and verify boot, the three filesystem UUIDs, `enp5s0` connectivity,
NVIDIA/Niri startup, login, and required mutable application data. Until then,
the repository result is complete while Neumann's deployment remains unproven.

### Roblox on Neumann (Sober)

Neumann enables NixOS' standard Flatpak support and reuses the workstation's
Wayland portals. After activating that configuration, install the official
[Sober Flathub package](https://vinegarhq.org/Sober/Installation.html) once as
`jungblee` (without `sudo`):

```sh
flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak install --user flathub org.vinegarhq.Sober
```

Launch **Sober** from Noctalia's application launcher or run
`flatpak run org.vinegarhq.Sober`. On first launch, keep **Automatic** selected
for Roblox installation, then sign in. If the launcher does not list Sober,
log out and back in to pick up Flatpak's desktop export paths.

Sober and its runtimes are Flatpak-managed, not pinned by `flake.lock` or
installed during NixOS/Home Manager activation. Run `flatpak update --user`
to update them, including matching NVIDIA runtime extensions after a driver
update. No global sandbox overrides, custom install services, or additional
flake inputs are needed. Sober is an unofficial, experimental Roblox runtime;
Roblox updates can affect compatibility.

## 1Password desktop, CLI, and SSH integration

Neumann, Torvalds, and Turing use NixOS' native 1Password modules. They install
the desktop app and the `op` CLI, create the setgid wrappers required by
1Password's Linux authentication protocol, and grant Jungblee the matching
Polkit policy. The graphical compositor starts the desktop app exactly once.
Niri and every desktop-matrix session export
`OP_BIOMETRIC_UNLOCK_ENABLED=true`; Ghostty's user service receives the same
value explicitly, so a fresh graphical terminal can authorize `op` through the
unlocked desktop app. Orion installs only the plain CLI; it has no desktop app,
local app integration variable, or 1Password SSH-agent socket.

The app keeps its account and security preferences in proprietary mutable
state, so complete these one-time settings after activating a workstation:

1. Open and unlock 1Password.
2. Under **Settings → Security**, enable **Unlock using system authentication**.
3. Under **Settings → Developer**, enable **Integrate with 1Password CLI** and
   **Use the SSH Agent**.
4. Keep 1Password in the system tray, but leave its own **Start at login**
   disabled because the compositor owns startup.
5. Open a new Ghostty window, run `op --version`, then run `op signin` and
   confirm that approval is requested through the desktop app.

On Orion, add the account once. `op-login` then signs in and keeps the
session in the current Nushell. `api42` is a separate project command that
resolves its two secret references and runs from any directory:

```nu
op account add
op-login
api42
```

Project arguments pass through unchanged, for example `api42 --format csv`.

For unattended or repeatedly scheduled 42api runs, use a read-only service
account limited to a dedicated shared vault. 1Password does not allow service
accounts to access the built-in `Personal` vault, so the existing `Winter`
item must first be moved or copied to that dedicated vault. Keep
`OP_SERVICE_ACCOUNT_TOKEN` out of Nix, the Nix store, shell profiles, and Git;
provisioning that external token is a separate operator action.

Local graphical clients point at `~/.1password/agent.sock`; remote SSH sessions
continue to use their forwarded agent. This separation prevents a workstation's
local socket and CLI preference from replacing the remote session's authority.

Jujutsu keeps working-copy mutations independent of that interactive signer:
local commits drop signatures during rewriting, and `jj git push` signs the
outgoing mutable commits as the publication boundary. Use `jj git push` rather
than a direct `git push`, which cannot enforce Jujutsu's sign-on-push policy.

For jj 0.47.1 and newer this uses
`revsets.git-sign-on-push = "~signed() & mine()"`; older jj, including Orion's
stable package, keeps `git.sign-on-push = true`. Both select unsigned outgoing
mutable commits authored by this user. `signing.behavior = "drop"` remains in
effect for local edits. The [upstream migration](https://github.com/jj-vcs/jj/blob/v0.47.1/CHANGELOG.md)
defines the equivalent revset.

Every graphical workstation declares `ssh orion` as `jungblee@91.200.242.43`
with agent forwarding.
There is deliberately no wildcard `IdentityAgent`: a fixed local 1Password path
would replace the forwarded socket after entering Orion. Never run `sudo jj` or
`sudo git`; doing so creates root-owned repository metadata and also discards
the user agent environment. If an old invocation already did that, inspect the
targets and repair only their ownership, for example from the repository root:

```nu
sudo chown -R $"($env.USER):users" .jj .git
```

Home Manager now owns `~/.ssh/config`. If the first activation reports a
collision with the former hand-written file, inspect and archive it once rather
than forcing an overwrite:

```nu
open ~/.ssh/config
mv ~/.ssh/config ~/.ssh/config.pre-nixconf
```

## Applications and command-line tools

The 2026-10-28 refresh queries every flake input. Ten direct inputs advance;
stable Home Manager and Zen were already current, and Ghostty's explicit master
pin stays fixed. Unstable's Mozc 3.35.6354
contains the [Qt UI fix](https://github.com/google/mozc/issues/1594), so the
stable-package fallback is removed. Zen 1.23.4b's hash matches its
[official release asset](https://github.com/zen-browser/desktop/releases/tag/1.23.4b),
so the old archive-hash override is removed too. The optional desktop matrix
uses the renamed `dux-shell` package/module; its `dms` CLI and session names stay
the same.

Codex and Claude Code are user capabilities on every host. Their packages,
along with Orion's T3 Code, BB, and Herdr packages, come from the separately pinned
`numtide/llm-agents.nix` input. Numtide tests this input against its own
`nixpkgs-unstable` graph, so this repository intentionally does not make that
input follow Orion's stable nixpkgs. The root flake projects the already
audited Numtide and Noctalia URLs/keys on the client side; the evaluated host
modules retain the same settings after activation. NixOS also allowlists those
exact URLs as
`trusted-substituters` for other untrusted clients. Jungblee's account module
also grants the named operator Nix administrator authority through
`trusted-users`. This lets the operator pass newly declared cache URLs and
keys to the daemon during the first build, before the next generation is
activated. Hosts also accept flake-provided Nix configuration automatically,
so normal deployments use:

```nu
nh os switch
```

After this policy is activated, adding a reviewed cache requires
its URL and exact key in the root flake's `nixConfig` plus the consuming host's
permanent settings. The normal command above can use it immediately; no separate
per-command acceptance flag, per-cache sudo fetch, daemon restart, or local
bootstrap compilation is needed.
An older running generation with root-only Nix trust does not gain these rights
merely from editing the repository; the policy change itself still needs an
approved system activation.

For a fresh installation, prepare and mount the target filesystems using the
standard NixOS installation procedure, check the selected host's hardware
configuration, then run this checkout's installer entrypoint:

```sh
sudo ./install torvalds
```

Replace the host as needed; additional `nixos-install` options pass through.
The entrypoint delegates to stock `nixos-install` and supplies
`--option accept-flake-config true` before its first flake evaluation. Thus the
installer can use the root flake's cache URLs and keys before any target system
settings exist, even with no saved trust choices in the installation medium.
It does not partition disks or change the live medium's persistent Nix settings.
Setting `nix.settings` only in the future target could not provide that first
installer process with cache settings.

This is root-equivalent Nix authority, not a cache-only permission. It applies
to every process running as `jungblee`, including T3 agents, without a separate
sudo prompt. The grant names this account only, not `@wheel` or all users.
`require-sigs = true` remains the configured default, but a trusted operator
can override restricted Nix settings. Automatic acceptance also applies to
other flakes, so using a flake includes trusting its `nixConfig` settings.

Cache admission and cache availability are separate: the exact pinned output
must actually exist in the cache, and changing upstream dependency pins can
lose that match. Do not add an unreviewed cache or public key merely because
an input contains `nixConfig`. See the [Nix daemon's trust settings](https://nix.dev/manual/nix/2.34/command-ref/conf-file.html#conf-trusted-substituters).

The shared baseline adds only Ghostty's terminfo; NixOS's built-in ncurses
already supplies tmux and standard terminal entries. Installing every terminal's
terminfo can require compiling unused terminal emulators when their outputs are
not cached. For system updates, use cached external package outputs rather than
adding source-building overrides to bypass a cache miss. Generating local NixOS
configuration files and wrappers is separate from compiling external packages.

Workstation Ghostty uses the regular `nixos-unstable` package, which now includes
1.4.0. Its launchers, service and theme consumers follow
`programs.ghostty.package`; the baseline terminfo selection remains host-local.

Ghostty starts Nushell directly so its upstream integration can wrap interactive
SSH with `ssh-env,ssh-terminfo`, including connections to unmanaged hosts. Nushell
loads Home Manager's session environment itself; SSH's Bash-to-Nushell login
path stays in place. Ghostty installs missing remote terminfo when possible and
falls back to `xterm-256color` if it cannot. Forwarded color/terminal metadata
still requires the remote SSH server to accept those variables. Scripts, Git,
SCP and other programs that invoke SSH directly do not use this shell wrapper.
Home Manager now owns the workstations' Nushell `env.nu`; migrate any existing
manual environment customizations into `programs.nushell.extraEnv` before activation.

Noctalia and its greeter use the workstation Nixpkgs release packages, keeping
their libc compatible with the system Mesa drivers and using the official NixOS
binary cache. The upstream flake inputs still supply the configuration modules;
they do not supply the runtime binaries. Initrd `*-modules-shrunk` derivations
select and copy the required kernel modules rather than recompiling the kernel.

### Coursework tools on Turing

Turing selects `hosts/turing/coursework.nix` for its course applications and
their required OS access. Removing that one import removes the selection;
other hosts do not inherit it. Packet Tracer is installed through Home Manager,
while the native VirtualBox host module supplies its GUI, matching kernel
modules, device permissions and default host-only network. Jungblee receives
`vboxusers` membership. Hardening remains enabled and the Extension Pack stays
disabled, following upstream defaults.

The current Packet Tracer pin is 9.0.1 and requires the official
`CiscoPacketTracer_901_Ubuntu_64bit.deb` from
[Cisco NetAcad](https://www.netacad.com/resources/lab-downloads).
Download it on Turing and register the original file before applying the configuration:

```sh
nix-store --add-fixed sha256 ~/Downloads/CiscoPacketTracer_901_Ubuntu_64bit.deb
```

The installer stays outside Git. A renamed or newer installer must match the
locked package's required filename and hash; do not replace its hash blindly.
The Nixpkgs wrapper supplies XWayland settings, desktop entries, icons and MIME
types. Sign in to Cisco normally in the application. After an approved system
activation and reboot, open Packet Tracer and VirtualBox from the application
launcher. Verify group membership, matching loaded VirtualBox modules and one
test VM. VM disks and application login state are mutable data, not Nix config.
Repository evaluation does not prove that a VM has started on Turing.

### Grok Bot on workstations and Orion

Torvalds, Turing, Neumann, and Orion install the official **Grok Bot desktop
client** through the existing `numtide/llm-agents.nix` package. This is separate from Grok chat and the Grok
Build CLI. All reuse the same package from the existing input lock; update it
through the flake inputs.

The upstream Linux package launcher includes `--no-sandbox`. This configuration
reuses that launcher; it is an explicit limitation of this packaged client.
Grok Bot's computer is provider-managed. Orion reuses its existing Xfce session
and standard XDG autostart for this client; it adds no Bot backend or T3 provider.

On a workstation, bring this checkout to the prepared commit and apply it with
the existing `nh os switch` workflow. Open **Grok Bot** from the launcher or run
`grok-bot`. Complete the browser sign-in described in the
[official setup guide](https://docs.x.ai/grok-bot/get-started). The app currently
uses Cursor authentication; let the account screen show which access or account
link is required. All four hosts register `grokbot://` and the older `sand://`
callback with `grok-bot.desktop` so the browser can return to the app. Complete
passwords, two-factor authentication, plan selection, and payment yourself.

On iPhone with iOS 18 or later, install the separate
[Grok Bot app](https://apps.apple.com/app/id6794501026) and sign in with the same
Cursor account. It shares the desktop's Bots and cloud computer; follow the
[mobile guide](https://docs.x.ai/grok-bot/mobile) if an existing Grok subscription
needs linking. ChatGPT remains a separate subscription; model selection and
ChatGPT usage sharing are not promised by this configuration.

Orion also installs Google Chrome for browser sign-in and registers its web URL
handlers. Its Grok Bot window opens in the existing Xfce/provider console.
For using Orion as the preferred web egress, follow the
[Orion setup and validation plan](docs/orion-grok-bot.md). The Bot's browser
remains in the provider cloud; T3 Default website logins are separate.

Package and configuration checks do not establish a successful GUI launch,
browser callback, login, or routing. Verify those after activation. To remove
the client, remove its shared workstation package and protocol associations,
and Orion's separate package, protocol associations, and autostart;
local app data and the provider's account/cloud data need separate user review.

### Exo on Orion

Orion supplies Exo's host prerequisites but does not package its source. Exo
keeps its self-modifying source, local state, and credentials in a writable
checkout, while a rootless user Docker daemon owns its sandbox. This avoids
giving Exo access to the root-owned Docker socket.

After activating the Orion configuration, reconnect SSH so the new session
receives `DOCKER_HOST`, then install Exo from its official checkout:

```nu
systemctl --user start docker
docker info
git clone https://github.com/exoharness/exo.git ~/Projects/exo
cd ~/Projects/exo
bash setup.sh
```

Do not pass `--install-deps`; Nix already supplies the host dependencies and
Exo's `mise.toml` supplies its language toolchains. The interactive setup owns
the API key and writes it only to Exo's user-private mutable state, never to
this repository or the Nix store.

For normal use, enter the checkout and run `./exo.sh`. `./exo.sh list` shows
the existing agents and conversations, and `./exo.sh stop-all` stops Exo while
preserving them. `./exo.sh fresh` deletes that state and is not a routine
restart command. Exo's own launcher manages its scheduler and adapters, so
there is no second Exo systemd service or Tailscale/Funnel ingress here.

### T3 Code on Orion

Orion runs T3 desktop as the single owner of its existing backend in a standard
LightDM/Xfce session. The deployed runtime uses the persistent Default profile
and the [native viewport correction](docs/orion-remote-input.md); an actual remote
Take control login and agent readback of the same account page have passed.
Earlier comparison variants remain available through their jj bookmarks and workspaces;
see [the comparison record](docs/orion-gui-variants.md).

The 2026-11-08 input refresh selects T3 0.1.7. Upstream now measures native CSS
viewports and publishes size changes, so the remaining backend correction and
desktop overlay are removed. Orion uses the cached upstream desktop wrapper,
including its Electron and Codex-only provider PATH. The unmodified backend
passes isolated pointer/text, zoom and resize checks with Electron 44.9.3.
Keep `KillMode=mixed`. This review does not deploy 0.1.7 or establish a new
production login result; remote Take control and session retention still need
verification after an approved deployment.

`t3code.service` follows `graphical-session.target`, waits for the
human to unlock the encrypted keyring through SSH, then binds only
`127.0.0.1:39773`. It retains the dedicated non-Git `Conversation` Project.
See [the session/browser setup](docs/orion-session-browser.md) for keyring
bootstrap and [the Default profile record](docs/orion-default-browser.md) for
the profile transition and validation limits.
BB and Herdr remain package-only tools without a declared daemon or listener.

The T3 service uses the exact Nix Codex executable and a separate
`~/.local/state/codex/t3-orion` home. It references the existing mutable Codex
authentication out of store, disables other T3 providers and provider updates,
and projects the canonical SecondBrain stdio MCP through its current mutable
checkout. Ordinary questions and learning discussion do not touch SecondBrain.
Named task/schedule/learning-state lookups use focused TaskNotes context without
a receipt. An exact unique owner lookup includes only that TaskNote, direct
TaskNote dependencies, and active direct TaskNote projects; broad notes,
history, and memory are reserved for explicit expanded recall. Task/dependency/learning/today views also surface only their relevant
outstanding review items, while whole-day views opt into global alerts. Exact
user-provided task creation, status, schedule, due date, estimate, and priority
can cross the typed revision boundary. Explicit TaskNotes timer start/stop,
reported duration, and the actual completion date use the same revision-aware
boundary; a forecast is never converted into a time entry. A model-inferred
`scheduled` start may also be applied as a soft activation or check-in after
bounded capacity, dependency, and fixed-event review. The model prefers the
nearest plausible approximate time over an empty or needlessly distant cue.
Inferred due dates, fixed-event changes, and relationship judgments first
remain proposals. Mapped `blockedBy` is the sole live dependency state; body
activation prose is context only. After explicit approval, the foreground uses
fresh owner context and `task.dependencies` to replace the exact mapped list,
then withdraws the proposal. Review resolution itself remains non-writing.
Only a durable mutation, proposal, review, or audit opens and reconciles a
transaction receipt. T3 SQLite and Codex history are runtime presentation;
TaskNotes-backed SecondBrain Markdown remains semantic authority.

An independent user timer runs bounded maintenance once per day at 04:15 KST
with up to 15 minutes of randomized delay. It uses an ephemeral pinned Codex
turn and the same typed MCP/state root, but no T3 thread or database. It checks
stale schedules, unfinished/dependency state, learning checkpoints, and mapped
TaskNotes time-entry totals/open sessions. It may apply only a model-inferred
soft `scheduled` start through the schedule-specific typed tool and a fresh
owner revision; the generic mutation tool remains unavailable. It fills an
absent value, adds a loose time without changing a human-selected date, and may
periodically rebalance only an exact provenance-matched model-authored cue.
An absent-value fill owns a loose date and time; adding a time to a human date
owns only that clock cue and never authorizes moving the date. The latest
explicit typed schedule touch revokes model authorship, including a same-value
confirmation. Missing, tied, malformed, or mismatched provenance protects the
value as human/unknown. A user-explicit future
`scheduled` value is the do-not-remind-before/next-check-in boundary. Once a
model cue elapses without work evidence, maintenance may place its next nearby
cue but also leaves one owner-scoped check-in for the next relevant
conversation. An expired human/unknown value is not rolled and instead gets a
clear-or-defer review. Cleanup, lifecycle, due, dependency, and other task
changes remain proposals.
An identical-value away-and-back edit performed only by a noncooperating UI
cannot be distinguished without adding a parallel vault marker; this is the
remaining conservative provenance limit.
The unattended path never invokes `rolling_planner.py --apply` or materializes
a separate session task. The timer cadence remains daily rather than attempting
to act as an exact-time notification service.

All four NixOS hosts explicitly enable the Tailscale client. After the first
switch on each host, enroll it once into the same tailnet account already used
by the phone:

```nu
sudo tailscale up --qr
```

Scan the QR code with the phone and complete the same identity-provider login.
The node identity is then retained under `/var/lib/tailscale`; no auth key is
stored in this repository and normal boots do not require another login.

Orion also advertises an exit node for optional internet access through its
Japanese connection. After applying its configuration, approve **Use as exit
node** under Orion's **Edit route settings** in the Tailscale admin console.
If the tailnet uses a restricted access policy, allow only the intended owner
to reach `autogroup:internet`; permission to reach Orion itself is not enough.

On the phone, select **Exit Node → Orion** when needed and **None** to stop.
On a NixOS client with this configuration applied:

```nu
sudo tailscale set --exit-node orion
sudo tailscale set --exit-node ""
```

The commands enable and disable the VPN respectively; run only the one needed.
No client selects an exit node automatically. While enabled, public internet
traffic uses Orion's connection; turning it off preserves normal tailnet access.
The workstation routing setting permits exit-node use without advertising an
exit node or enabling IP forwarding on those machines. See the
[Tailscale exit-node guide](https://tailscale.com/docs/features/exit-nodes).

Orion privately exposes T3 through Tailscale Serve. T3 itself remains bound to
`127.0.0.1:39773`; the launch broker is reachable only through its user-owned
`/run/t3code-tailnet-launch/launch.sock` Unix socket. No T3 TCP port is opened
in the public firewall, and Tailscale Funnel is not used. After enrolling
Orion, complete the one-time MagicDNS/HTTPS consent and install both Serve
handlers with:

```nu
sudo orion-t3-tailnet-onboard
```

The command prints the active `https://orion.<tailnet>.ts.net` URL. Open its
`/launch` path on the phone and add that page to the home screen. `/launch`
checks the current Tailscale owner identity and the existing T3 browser cookie.
If the 30-day browser session has expired, it transparently creates a 60-second,
one-use pairing grant and returns to T3. The short grant is therefore never a
monthly manual step or a long-lived bookmark.

HTTPS certificate issuance publishes the Orion machine name and randomized
tailnet DNS suffix in Certificate Transparency. After enrollment, disable key
expiry for the always-on Orion node in the Tailscale Machines page; keep normal
expiry for the phone and laptops. For T3, tailnet access policy should grant only
the owner identity access to Orion TCP 443. Existing broad grants must also be
removed or narrowed because grants are additive.

Check the result on Orion with `tailscale status`, `tailscale serve status`,
`systemctl status t3code-tailnet-launch`, and
`systemctl status t3code-tailscale-serve`. The first end-to-end test must come
from the phone or another tailnet device; a local Orion request has no remote
Tailscale user identity header.

Key-only SSH forwarding remains the recovery path. On a client that has the
`orion` SSH alias, keep this tunnel open and use `t3-orion-pair` on Orion if the
tailnet or Serve control-plane state is unavailable:

```nu
^ssh -NT -o ExitOnForwardFailure=yes \
  -L 127.0.0.1:39773:127.0.0.1:39773 orion
```

Inspect the T3 process with `systemctl --user status t3code` and
`journalctl --user -u t3code` on Orion. Do not run T3's `service install`,
updater, built-in Tailscale switch, or `npx ...@latest`; Nix owns the process,
network ingress, and package version as separate results.

Inspect background maintenance with
`systemctl --user status secondbrain-maintenance.timer` and
`journalctl --user -u secondbrain-maintenance`. A manual one-shot is
`systemctl --user start secondbrain-maintenance.service`; success requires a
typed `no-op` or `needs-review` receipt readback (an already-final
`reconciled` receipt is accepted only on retry).

After the activity-ledger rollout is explicitly deployed, inspect transport
capture with `systemctl --user status t3-activity-export
secondbrain-activity-capture.path secondbrain-activity-capture.timer` and
`journalctl --user -u t3-activity-export -u secondbrain-activity-capture`.
The exporter reads the live WAL database query-only and keeps the stock cached
T3 package; a source backlog or compatibility failure blocks secretary synthesis
without blocking the drain of an already-private spool. Inspect the readable
weekly projection with
`systemctl --user status secondbrain-weekly-secretary.timer` and
`journalctl --user -u secondbrain-weekly-secretary`. The 21:30 KST calendar
entry plus up to 45 minutes of jitter is a soft maintenance wake-up, not a
TaskNotes promise or work-time record. Architecture and failure boundaries are
recorded in [ADR 0014](docs/adr/0014-capture-t3-activity-before-weekly-secretary-synthesis.md)
and [ADR 0015](docs/adr/0015-preserve-t3-cache-with-a-read-only-event-sidecar.md).
Deploy this change from an external SSH/tmux session: activation may restart
T3, and persistent timers may immediately begin the bounded history backfill.

The isolated safe-default evidence was recorded against T3 v0.0.33 and is not
automatically inherited by the currently pinned v0.1.7. Until the fresh-thread
permission path is reverified, select **Supervised before the first message of
every fresh thread**. The service-specific Codex defaults and typed MCP do not
override a T3 thread's explicit Full-access request. T3 also requires a
documented Codex compatibility feature switch for MCP elicitation transport,
and the current conversation lifecycle instruction is best-effort rather than a
pre-provider transaction. These bounded costs and their removal triggers are
recorded in [ADR 0010](docs/adr/0010-activate-the-orion-t3-loopback-rollout.md).
Repository checkpoint/revert safety and the canonical raw SecondBrain Project retain the separate
[ADR 0009](docs/adr/0009-separate-t3-conversation-runtime-from-repository-work.md)
Jujutsu, hook, and writer gates. Explicitly authorized repository work follows
the bounded workflow below; it does not establish that T3's Git revert is safe
for a colocated Jujutsu working copy.

#### Workstation desktop clients for Orion

Torvalds, Turing, and Neumann install the same pinned T3 `desktop` output through
Jungblee's shared workstation Home configuration. Torvalds' optional four
desktop-matrix sessions inherit the same app once. The upstream desktop
application remains cacheable; there is no separate T3 source build or new
provider selection. Installation adds no login autostart, systemd service,
or scheduled task.

After an explicitly approved deployment on a workstation:

1. Open **T3 Code (Beta)** from the desktop launcher, or run
   `t3code-desktop` in a terminal. Nix owns app updates; use the pinned package
   rather than the app's updater or a separate installer.
2. For use as an Orion client, open **Settings → Connections** and switch off
   **Local environment**. Upstream defaults this switch to **on**, so the first
   app launch can start a local backend before you change it. Switching it off
   restarts the app without a local server, agents or terminals; saved
   connections and local history are retained. Nix leaves this mutable app
   preference to the user. Enable it again only when local workstation work is
   wanted; it is not needed for Orion work.
3. Sign in to the same **T3 Connect** account already linked to Orion and
   choose the existing **Orion** environment in Connections. Do not run a new
   `t3 connect` host setup on the workstation for this purpose. Open the existing
   Orion project/thread: providers, Codex authentication, workspaces and active
   agents remain on Orion. No Orion credential files need to be copied to
   the workstation, and T3 Connect sign-in is separate from provider
   authentication.
4. Open that thread's browser panel and select its existing **server** tab.
   Remote server tabs stream from Orion. If a new tab opened on the local
   desktop instead, use **Open in Orion's browser** when that runtime switch
   is offered. **Open on this computer** selects a different browser and does
   not share Orion's website login session.
5. In the remote preview, select Orion's **Default** server tab and use
   **Take control** to enter website credentials and two-factor codes directly
   on the website. Use **Release control** afterward so the agent can read the
   same tab/profile. Native viewport publication supplies the coordinate
   information remote input needs. Website login is separate from
   T3 Connect and Codex authentication; do not send passwords through chat.

The desktop app is an additional client, not a requirement for server browser
support. T3's web client also supports environments advertising
`serverBrowser`. A server tab being `available=true` does not prove a client
has displayed it, and installing this app does not establish that input works.
The earlier D candidate read the human-authenticated Google account in an
`orion-auth` native tab and a second tab with that profile. The deployed E
candidate has also read the intended Google account in a native Default tab.
The deployed [native viewport correction](docs/orion-remote-input.md) passed
isolated native pointer/text tests and an actual remote login: the user took
control, completed Google sign-in and released control, then the agent read the
intended account in the same Default tab. A provider-console login alone was
not used as proof of remote input.
The [desktop lifecycle correction](docs/orion-desktop-lifecycle.md) is deployed:
parent-first termination exited successfully within two seconds, systemd reaped
the remaining helpers, and a new native Default tab read the same signed-in Google
account after restart without reauthentication. See the pinned upstream
[remote browser and desktop-only-client guide](https://github.com/pingdotgg/t3code/blob/v0.1.7/docs/user/remote-access.md).

#### Browser and HTML previews

T3 manages a hash-pinned Chrome for Testing headless shell under
`~/.local/state/t3code/orion/tools/chrome-headless-shell/`. Its first use may
download the browser; outbound access to `storage.googleapis.com` and writable
T3 state are prerequisites. `html_preview` and general headless profiles use
it. The Default candidate uses Orion's native Electron with T3's built-in
persistent `default` profile. Backend profile registration and native/headless
selection remain upstream; upstream now also supplies the native viewport to
viewers. An unattached native tab can use a separate
headless context, so verify the actual runtime and account rather than treating the
profile name as authentication evidence. The existing `orion-auth` session is
preserved; adopting Default does not transfer its login automatically.
See the [Default candidate and remaining checks](docs/orion-default-browser.md).
`html_render` can publish an HTML answer even when the browser fails,
so successful publication alone does not verify rendering.

`hosts/orion/t3/t3-runtime.nix` supplies the browser's libraries through a
service-local `NIX_LD` and `NIX_LD_LIBRARY_PATH`, using Orion's stable package
set and existing host nix-ld loader. A private Fontconfig configuration supplies
DejaVu, Noto CJK Sans and color emoji. The cached original T3 and browser
executables stay unchanged; Orion uses the upstream desktop output without a
local overlay. Electron and its backend inherit only T3's exact libsecret library path.
`T3CODE_SERVER_BROWSER_SANDBOX=1` retains
Chrome's sandbox under the nonroot service. Do not use `sudo t3 browser setup`,
patch the downloaded binary, or disable the sandbox to repair NixOS libraries.

After an approved deployment, check `preview_status`, then `preview_open` with
`profileId="default"` and
`preview_snapshot` on a disposable page. Preview a small HTML document with
Korean text and emoji through `html_preview` before publishing with
`html_render`. These tool calls must succeed in the restarted service; Nix
evaluation or a standalone browser version check cannot establish that result.

#### Repository projects, implementation and review

1. Register the actual repository directory as a T3 Project, through the app
   or `t3_project_create` with its absolute `workspaceRoot`. Inspect
   `t3_project_list` first: `nixconf` is already registered at
   `/home/jungblee/nixconf`. Keep ordinary conversation in `Conversation`;
   neither `$HOME` nor the canonical SecondBrain vault is a substitute project.
2. Keep implementation and independent review as separate assignments. Give an
   implementation task one outcome, an allowed file scope, and validation
   requirements. Give review a precise commit/diff and a read-only brief;
   address findings in the implementation thread. Codex alone can fill both
   roles. Discover models/options with `orchestrator_capabilities`; additional
   provider installations are not needed. Preserve selected model options in
   `delegate_task.target.options`, including inherited options when applicable.
3. When requesting child work in a separate checkout, use `delegate_task` with
   `isolation: "worktree"` and retain its `taskId`. Each independent review
   round is a new delegation with prior findings and responses included. Use
   `t3_thread_launch` with an explicit `workspaceStrategy` only for a requested
   separate top-level conversation. `create_threads` shares the caller's
   checkout. A shell `cd` or `git worktree add` does not bind a T3 thread to a
   workspace. Reuse an existing checkout through `existing_worktree` when that
   is the intended workspace.
4. A new worktree starts from a commit, not uncommitted parent edits. In this
   colocated repository, inspect `jj status` and select the intended committed
   base first. T3's worktrees are Git checkouts, not automatically jj workspaces.
   Keep the existing jj bookmark, sign-on-push and forwarded-agent policy;
   do not use T3 checkpoint/revert as jj recovery or disable signing when a
   push fails. Inspect the agent with `SSH_AUTH_SOCK=~/.ssh/auth_sock ssh-add -l`
   from Bash and restore the workstation's forwarded agent if needed.
5. Bind project setup to the project, using **Settings → Project → Actions**
   and the worktree-creation trigger (`runOnWorktreeCreate`). Nix supplies the
   service's Git, jj, gh, Nix, Bash, Python, direnv and mise; language versions,
   compilers, dependency installation and build/test commands belong in each
   repository's dev shell or mise configuration. Run, for example,
   `nix develop --command nixfmt --check hosts/orion/t3/t3-runtime.nix` in this
   repository, or `mise exec -- <project-command>` in a mise project. Reviewed
   direnv projects can use `direnv exec . <project-command>` after explicit
   trust. A setup script's exported variables do not persist into later agent
   processes: use the environment command for each action.

T3 terminal/setup sessions use a service-local Bash launcher with `--norc`.
This avoids the human Bash-to-Nushell trampoline breaking T3's POSIX setup
completion protocol. SSH and ordinary human shells keep their existing policy.
The service's fixed PATH deliberately does not import every interactive
profile package. Project selection, setup actions, thread model, permission mode
and workspace defaults stay in T3/project settings; Nix does not rewrite these
per-project choices.

That PATH includes `tailscale` for T3's remote editor discovery. For a Connect
connection, **Open in Zed** asks the local Zed to open Orion's project over SSH;
it does not reuse Connect's transport. T3 advertises the current MagicDNS name
before its mDNS fallback. Without the CLI, it silently offers `orion.local`,
which need not resolve from a remote client. The client still needs tailnet
access and its existing SSH key. No editor hostname is hard-coded in Nix.

#### Pull requests, scheduled work and remote notifications

The service already supplies `gh` and uses Jungblee's existing GitHub login.
`gh auth status` checks API authentication; SSH transport and signing separately
require the forwarded agent. Link each PR with `link_pull_request` immediately
after creation or when starting work on it, even if `gh` created it; verify
with `list_thread_pull_requests`. For requested monitoring, use
`watch_pull_request` and yield so T3 wakes the owning thread on changes. Finish
with `unwatch_pull_request`. No second shell polling loop or systemd timer is
needed, and an agent finishing a run does not prove that a PR merged.

T3 owns its persistent scheduled tasks. Create them only when requested, with
an explicit project, workspace, provider/model and destination thread.
`schedule_task` takes a structured interval, fixed-time or webhook schedule;
fixed-time schedules run in Orion's `Asia/Seoul` timezone. Existing-thread
delivery is the default; use `bindToCurrentThread=false` only when each run
should start a new conversation. Deleting the destination thread deletes its
bound schedules. Report the returned next run or webhook URL after creation.

T3 Connect's public application identifiers are already declared in
`t3-connect.conf`; login, environment linking and preferences remain mutable
app state. Inspect the same instance with
`t3 connect status --base-dir ~/.local/state/t3code/orion`. In this deployment,
use **Settings → Connections** to link/enable it; do not install another T3
background service. Its managed tunnel needs outbound connectivity (including
Cloudflare port 7844), not a public inbound T3 port. Tailscale `/launch` and SSH
remain independent access paths.

A public webhook URL requires the T3 Connect managed tunnel. Configure request
filters and replay keys in the task, and receive signing secrets through
`request_secret`, never through chat or Nix. A signed payload can still contain
untrusted text. No webhook, schedule, or external subscription is provisioned
by this Nix configuration.

For completion/approval/input alerts on the phone, enable **Publish agent
activity** under the environment's **Settings → Connections** and **Device
Notifications** in the mobile app, sign in
to the same T3 Connect account, and allow OS notifications. Tailscale access
alone does not deliver background push. The 2026-10-22 read-only inspection
found Connect authenticated, linked and reachable, but
`publishAgentActivity=false`; mobile delivery remains unverified until that
preference is enabled and an actual notification is received.

T3 run/thread/PR/scheduler state describes execution in the app. Actual task
completion, study progress, schedules and time entries remain SecondBrain's
typed state. The V2 activity exporter still excludes scheduled inputs,
cross-thread handoffs, notifications and other agent-generated messages, and
deduplicates migrated/snapshot events. Do not add a second foreground capture
or turn automated activity into user work evidence. See the pinned upstream
[project settings](https://github.com/pingdotgg/t3code/blob/v0.1.7/docs/user/project-settings.md),
[remote access](https://github.com/pingdotgg/t3code/blob/v0.1.7/docs/user/remote-access.md),
and [mobile notifications](https://github.com/pingdotgg/t3code/blob/v0.1.7/docs/user/mobile-notifications.md)
for the app-owned controls.

### Ritchie Remote Desktop

Neumann, Torvalds, and Turing install the declarative `ritchie-rdp` launcher. Search for
**Ritchie Remote Desktop** in Noctalia or run this command in a graphical Niri
session:

```nu
ritchie-rdp
```

The launcher opens a dedicated profile in the pinned Remmina 1.4.43 graphical
frontend. Remmina uses libfreerdp 3.30.0 directly as its RDP backend, with
H.264, NLA, dynamic resolution, automatic reconnect, remote audio, clipboard,
and RDP-UDP transport available. It connects through the Tailscale MagicDNS
name `ritchie` as the local Windows account `RITCHIE\User`; no fixed tailnet IP
is part of the profile.

Home Manager seeds one private mutable profile under
`~/.local/share/remmina/` only when no profile carries the managed Ritchie
marker. Remmina may rename its profile file after graphical edits, so the
launcher resolves that marker instead of depending on a filename. Open the
full Remmina app, select **Ritchie**, and choose edit to change display,
toolbar, fullscreen, quality, monitor, clipboard, audio, or device options.
Later activations preserve the edited profile; an ambiguous duplicate marker
fails closed instead of opening an arbitrary connection.

The safe initial profile uses a single dynamically resizing window because
native Wayland multi-monitor behavior is less reliable; enable multi-monitor
in Remmina only after testing it with the current Niri layout. Clipboard and
local audio are enabled, while drive, microphone, USB, printer, serial,
parallel, smart-card, gateway, and SSH-tunnel redirection start disabled.

Enter the account's actual Windows password in Remmina; a Windows Hello PIN
will not work for RDP. Selecting password storage uses the workstation's
GNOME Keyring/libsecret integration. No password, PIN, certificate bypass, or
credential is stored in this repository or placed on the command line. The
initial profile keeps NLA and certificate verification enabled; confirm the
first fingerprint and investigate an unexpected later certificate change
instead of selecting an ignore-certificate option.

Ritchie remains Windows-owned mutable state: Remote Desktop and NLA must stay
enabled, Tailscale must run unattended, and the PC must remain powered and
awake. Its Windows Firewall should permit RDP only from the intended tailnet
peers. Tailnet policy should separately grant only the owner identity access to
Ritchie TCP and UDP 3389. Do not expose 3389 through a router port-forward or
Tailscale Funnel.

### Ritchie game streaming

All three workstations install the unmodified `moonlight-qt` client. Open
**Moonlight** from Noctalia; there is no Gamescope wrapper or second settings
file. Pairing keys and quality preferences stay in Moonlight's own mutable
profile. Neumann's server configuration and the existing RDP setup are unchanged.
Installing this client does **not** install or configure Sunshine on Windows.

One-time Ritchie setup, through the existing RDP connection:

1. Install the Windows AMD64 MSI from the
   [official Sunshine release](https://github.com/LizardByte/Sunshine/releases/latest).
   Use its normal Windows service, not a separate copy started inside RDP.
   Open `https://localhost:47990` **on Ritchie**, create the local management
   credentials, and keep them out of Nix and shell commands.
2. Without a monitor or dummy plug, install a signed
   [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver)
   and create one SDR display, initially 1920×1080 at 60 Hz. Select that device's
   ID as Sunshine's output; do not mistake the temporary RDP display for it.
   Keep a working RDP recovery path when changing display drivers.
3. Keep UPnP off. In Windows Firewall, restrict Sunshine's installer-created
   inbound rules to the intended client's Tailscale addresses rather than adding
   narrower rules beside unrestricted ones. Permit the required streaming ports
   in tailnet policy too: TCP 47984, 47989, 48010 and UDP 47998, 47999, 48000.
   Keep the management UI local (`origin_web_ui_allowed = pc`); no router
   forwarding, Funnel, or public management port is needed.
4. In the workstation's Moonlight, add `ritchie.tail40b338.ts.net` manually and approve
   its pairing PIN in Ritchie's Sunshine UI. Use the **Desktop** entry initially.
   Streaming uses the Windows console desktop, not an independent RDP session;
   resolve any RDP-to-console session transition before testing game capture.

For the first test, use fullscreen, 1080p/60 FPS, H.264, SDR, and around 15 Mbps.
Leave **Optimize mouse for remote desktop instead of games** off for relative
mouse input. Check hardware decoding and network/frame drops with
**Ctrl+Alt+Shift+S**. **Ctrl+Alt+Shift+Z** releases input capture and
**Ctrl+Alt+Shift+Q** disconnects while leaving the host application running.
Run `tailscale ping ritchie` **on the streaming workstation** and prefer a direct connection;
an Orion-to-Ritchie measurement does not establish the gaming client's latency.
Raise frame rate only after checking both displays, the GPU, and network capacity.

Sunshine shares the console session: it does not provide RDP-style local screen
locking or an independent Windows login. With a virtual display selected,
`dd_configuration_option = ensure_only_display` can disable other displays during
streaming, but this is not a security boundary or a guarantee against hot-plugging.
Test physical-screen behavior if privacy is required. Current Sunshine's paid
Virtual HID Driver is optional; start with ordinary keyboard/mouse input and
check the actual game's compatibility before considering additional drivers.

References: [Sunshine setup](https://docs.lizardbyte.dev/projects/sunshine/latest/md_docs_2getting__started.html),
[display/network options](https://docs.lizardbyte.dev/projects/sunshine/latest/md_docs_2configuration.html),
and [Moonlight setup and shortcuts](https://github.com/moonlight-stream/moonlight-docs/wiki/Setup-Guide).

### Other workstation applications

Neumann, Torvalds, and Turing use Home Manager's Obsidian module with its desktop
CLI enabled and Zed as their graphical development editor. Their commands are `obsidian`,
`obsidian-cli`, and `zeditor`. All hosts enable `nix-ld` as the compatibility
fallback for ordinary Linux binaries downloaded by trusted editor extensions.
Each host selects that ABI policy explicitly; nix-ld neither trusts nor
sandboxes a binary, and Nix packages remain the preferred source for stable
language tooling. The bounded exception and its removal triggers are recorded
in [ADR 0002](docs/adr/0002-enable-host-wide-nix-ld-compatibility.md).

The common baseline does not accept flake-provided Nix configuration without
explicit confirmation, and it requires signatures for substituted paths. A
feature that needs another binary cache must therefore declare its URL and
exact public key at the same ownership boundary; the configuration does not
grant blanket trust to nix-community or automatically trust arbitrary flake
`nixConfig` values.

Neumann, Torvalds, and Turing use the locked nix-index-database Home Manager module for
`nix-locate`, Nushell command-not-found suggestions, and comma. The database is
generated from nixos-unstable, so Orion's 26.05 package universe intentionally
does not consume it. The database advances only when its flake input is
updated and the system is rebuilt; it is not downloaded into mutable user
state on a timer. Use `nix-locate` to find the package containing a file and an
explicit comma to run a command without adding it to the profile:

```nu
nix-locate bin/cowsay
, cowsay hello
```

Comma caches the selected provider but re-evaluates its realized path against
the current `nixpkgs` reference (`COMMA_CACHING=1`). This trades some repeat
latency for avoiding an old executable merely because garbage collection has
not removed it yet. Plain `comma` and `nix-index` packages are not installed in
parallel with the database-provided wrappers.

Orion does not install the desktop Obsidian package: `obsidian-cli` only controls
an already-running GUI application. Nix instead provides Node.js and places
`~/.local/bin` on `PATH`; it does not declaratively install Obsidian Headless.
After the first activation, install it once as mutable operator state:

```nu
npm install --global --prefix ~/.local obsidian-headless
ob login
ob sync-list-remote
ob sync-setup --vault "REMOTE_VAULT_NAME_OR_ID" --path /absolute/path/to/local-vault
```

Replace the example vault identifier and absolute path with the intended remote
and local vault. `sync-setup` prompts for the end-to-end encryption password
when it is not supplied; do not put that password in this repository or shell
history.

Orion now owns the continuous-sync lifecycle as a `jungblee` systemd user
service. Before the first switch from the former tmux lifecycle, stop the old
`ob sync` pane with `Ctrl-C` and verify that no continuous process remains; the
declarative unit does not kill or adopt an independently started writer.
After switching, use:

```nu
systemctl --user status obsidian-sync.service
journalctl --user -u obsidian-sync.service -f
systemctl --user restart obsidian-sync.service
```

The unit uses Nix's Node.js runtime and the mutable `~/.local/bin/ob`, token,
vault mapping, and vault content owned by `jungblee`. It passes the exact
`/home/jungblee/Projects/SecondBrain` path, starts from the user manager's
`default.target`, and restarts ordinary exits after 15 seconds. Linger keeps
that user manager independent of SSH login sessions. Missing executable, token,
or vault directory prevents startup rather than creating fake state. After a
repeated-failure start limit, repair the prerequisite and recover with:

```nu
systemctl --user reset-failed obsidian-sync.service
systemctl --user restart obsidian-sync.service
```

`ob sync-status` currently exposes vault configuration, not a stable last
successful transfer timestamp or replication lag. Therefore an active process
is lifecycle evidence, not proof that the remote replica is current; the doctor
reports replication freshness as `UNPROVEN`. It observes linger, the loaded
unit, its main PID, one exact continuous process and mutable prerequisites, but
never installs the npm package, logs in, starts, or restarts the service. The
current lifecycle and recovery boundary are recorded in
[ADR 0008](docs/adr/0008-run-secondbrain-sync-as-an-orion-user-service.md),
which supersedes the historical manual decision in
[ADR 0004](docs/adr/0004-run-obsidian-sync-manually-in-tmux.md).

The shared `a` alias and tmux bindings remain general interactive tools; they
no longer own Obsidian Sync. `a` creates or reattaches the `main` session.
Detach with `Ctrl-a d`; use `Ctrl-a c` for a window, `Ctrl-a |` / `Ctrl-a -`
for panes, `Ctrl-a h/j/k/l` to move, `Ctrl-a H/J/K/L` to resize, `Ctrl-a z` to
zoom, and `Ctrl-a [` for vi-style copy mode.

Note content remains ordinary Markdown for Codex and other tools. The npm
package, authentication, and vault state are mutable operator data under the
user's home and XDG directories, not Nix configuration.

## Laptop power and fingerprint

Torvalds and Turing currently select the same TuneD/TLP/logind values in their
own host-local power modules. The values may diverge when hardware-specific
power evidence requires it; that is why the modules are not in the shared
profile directory.

The T14s hardware module already selects Linux `deep` suspend. Keep the BIOS
setting **Config → Power → Sleep State** on **Linux**; do not duplicate that
kernel parameter or add a second power tuner. TuneD is the sole profile owner
on each workstation, and TLP stays explicitly disabled because the hardware
profile would otherwise enable it by default.

logind translates a short physical power-button press into suspend. Noctalia
holds a delay inhibitor until Niri's session lock is established, so the lock
and suspend remain one ordered transaction. Verify the declared and runtime
sides from Nushell:

```nu
open /sys/power/mem_sleep | str trim
busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager HandlePowerKey
systemd-inhibit --list --mode=delay
noctalia config export full | from toml | get lockscreen
```

Fingerprint authentication is intentionally limited to Noctalia's lockscreen
and Polkit authorization. Noctalia talks to fprintd directly, while PAM
fingerprint authentication is enabled only for `polkit-1`; greetd, login, sudo,
su, and remote administration remain password- or key-authenticated. After the
first rebuild, update the reader firmware and enroll one finger as mutable
machine state:

```nu
lsusb | find 06cb:00bd
fwupdmgr get-devices
sudo fwupdmgr refresh
sudo fwupdmgr get-updates
sudo fwupdmgr update
fprintd-enroll -f right-index-finger jungblee
fprintd-list jungblee
fprintd-verify -f right-index-finger jungblee
```

Firmware changes may require a complete shutdown and power-on. Nix enables the
service and constrains its consumers; it never attempts to flash firmware or
enroll biometric data during activation.

## Dynamic theme ownership

Nix owns one shared Starship prompt policy. Orion asks Home Manager to render it
as a static configuration. Neumann, Torvalds, and Turing give the same policy to
Noctalia, which renders the complete live configuration in Noctalia's XDG state directory
whenever the palette changes. It first renders a staging file and then publishes
with a same-directory atomic rename, so Starship never observes a partially
written document.

The Starship template includes the prompt policy and its terminal-color palette
in one Nix-generated TOML document. Noctalia 5.4
[moved its built-in Starship template to the community catalog](https://github.com/noctalia-dev/noctalia/commit/1407471c6db77deccfa6392f1026081ec635e7d1);
this configuration keeps its own palette mapping. After updating Noctalia, run
`nix build --no-link .#checks.x86_64-linux.theme-projection-contract` to verify
that every selected local template input exists. Evaluation alone cannot check
files inside an unbuilt package.

The workstation's dynamic-theme capsule assigns each declared consumer an
explicit writer boundary. Nix owns the reviewed default selected-ID inventory
and declarative consumer selectors. Noctalia's GUI may overlay that inventory
with an effective local selection. For an already selected ID, the trusted
community upstream owns the runtime-updated manifest, generated leaves, and hook
commands and fields; selecting an ID therefore accepts later same-ID topology
changes unless that ID is removed or pinned locally. Noctalia owns the cache and
apply lifecycle plus the runtime fields and lines named below:

- Btop, Ghostty, GTK 3/4, Helix, Niri, and Qt use explicit templates from the
  pinned Noctalia package and retain their local, bounded projections.
- The reviewed community inventory explicitly selects `bat`, `discord`,
  `fastfetch`, `lazygit`, `obsidian`, `yazi`, `zed`, and `zen-browser`. These
  are all currently installed consumers with compatible catalog entries. There
  is no wildcard, catalog-wide opt-in, or automatic adoption of a new entry.
- Vesktop selects only the official Discord Midnight output
  (`noctalia.theme.css`); the other Discord variants are rendered but are not
  enabled.
- Starship uses the complete-document renderer described above.

### Native toolkit structure and dynamic color

GTK and Qt share Noctalia's palette, not one global replacement widget theme.
GTK 4 and libadwaita retain their native Adwaita structure: neither a global
`gtk.theme`, a GTK 4 theme workaround, nor `GTK_THEME` is set. Their stable
`gtk.css` root imports only Noctalia's generated color leaf. After both GTK 3
and GTK 4 leaves have rendered, the final full GTK hook applies the resolved
light/dark preference. It also selects the installed `adw-gtk3` or
`adw-gtk3-dark` variant for GTK 3, while GTK 4 continues to use native
Adwaita/libadwaita structure.

Qt is an explicit Home Manager endpoint rather than a Stylix Qt target. Qt 5
and Qt 6 use qtct with the built-in Fusion style, enable their Noctalia custom
palette, and retain the declared WhiteSur icons and Sarasa fonts. Standard file
dialogs go through XDG Desktop Portal and Niri routes FileChooser to the GTK
portal. There is no Kvantum package or theme, and use of GTK/GNOME portal
backends does not install or delegate appearance to a full GNOME desktop.

The evaluation-time desktop-theme contract checks packages, effective toolkit
options, Qt session variables, the absence of Kvantum, and portal routing on
Neumann, Torvalds, and Turing. Doctor separately compares the active
generation's GTK 3/4 settings and root imports, both qtct configuration files,
and the live GSettings GTK theme and color scheme against the current Noctalia
receipt mode. These checks do not prove every application's visual result or
hot reload; representative GTK 3, libadwaita, Qt 5, and Qt 6 applications still
need a light/dark runtime check after activation. The ownership and evidence
boundary is recorded in
[ADR 0016](docs/adr/0016-separate-toolkit-structure-from-noctalia-palette.md).

Nix owns that default selected-ID inventory and the stable consumer selections;
Noctalia's UI overlay may choose a different effective inventory. Home Manager
keeps the Bat, Fastfetch, and Lazygit settings roots absent and mutable instead
of placing store-backed files where their reviewed community hooks must merge
colors. The independent theme worker creates the mutable Bat root and its
Ghostty syntax mapping, and creates a strict `{}` Fastfetch root only when it is
missing. It preserves an existing path; the workstation closure also supplies
the hook's declared `jq` prerequisite. Community hooks are likewise
delegated the bounded root mutations needed to enable the generated theme in
Obsidian vaults, Yazi, and discovered Zen profiles. These roots are
runtime-owned rather than competing Home Manager files.
Vesktop and Zed watch their generated leaves and are the consumers for which the
topology claims live color refresh. The Doctor's representative structure checks
only show that a plausible generated leaf is present; the live claim additionally
requires a running instance to observe a palette
change. Bat, Fastfetch, Lazygit, Obsidian, Yazi, and Zen have next-process or
next-load semantics; an already-running consumer may still need its own reload
or restart.

Community metadata and template files arrive asynchronously. A bounded session
retry observes each selected cache independently for the full 90-second window,
even when an already-current cache succeeds immediately. Whenever the set of complete
ID-plus-catalog-content generations grows, it requests another forced template
application. One failed download therefore does not prevent scheduling an apply
request for another current ID, and a same-ID upstream update is not confused
with old work.
Each request records its starting frontier and the preceding terminal receipt.
After Noctalia atomically publishes a newer receipt, only generations present
in both the request-start and receipt-time frontiers are locally retired from
the retry set. A generation that arrives while the worker runs therefore
requires another request. Once all eight current generations have this
scheduling-plus-later-terminal observation, the retry atomically publishes a
status tied to the active inspector, exact receipt bytes, and cache frontier.
Noctalia exposes no request identifier, so a pre-existing concurrent worker may
have produced that receipt; Doctor deliberately keeps exact bootstrap
correlation `UNPROVEN`. The status and Vesktop/Zed color comparison also do not prove the current Noctalia
palette, every community hook, or running-consumer refresh. Later normal palette
receipts update the status receipt hash only while that exact cache frontier
remains unchanged; a content update deliberately returns the evidence to
`UNPROVEN` until the bounded retry observes it.
The same theme worker removes the exact legacy partial Vesktop
leaf; other CSS and every community-rendered Midnight leaf are left untouched.
Because Noctalia exposes only a global apply operation, the current frontier is
scheduling evidence rather than execution scoping: each expansion attempts every
selected cached manifest, including a stale-but-runnable one. Normal palette changes use
Noctalia's hot-reload path afterwards. If the catalog
or the Discord Midnight stylesheet import is unreachable, the desktop remains
usable but community coverage is degraded; Vesktop in particular may show only
partial or default styling because Midnight imports its maintained base over the
network.

Steam is the only installed catalog consumer deliberately excluded because its
template requires an undeclared Millennium and Material Theme setup. Every
other unselected catalog ID belongs to an absent application. Catalog presence
alone is not enough to add an ID: install its consumer and assign its root
owner, prerequisites, activation semantics, and evidence first.
That review is reactive, not an enforcement gate, for a later manifest change
inside an already selected ID.

Niri starts the foreground `noctalia` executable directly. There is no startup
wrapper, daemon mode, systemd user service, separate supervisor, or automatic
restart policy. `programs.noctalia.settings` supplies reviewed declarative
defaults, while Noctalia's GUI-written `settings.toml` is the supported final
overlay. UI choices including `theme.templates` and lockscreen values may
therefore override Nix defaults and are not Doctor failures. Reset the relevant
UI override when adopting the Nix default again.

Niri enables background blur by default for windows, layer-shell surfaces,
and their popups. The policy is shared by Neumann, Torvalds, and Turing and uses
Niri's native blur strength. Ordinary windows retain the efficient xray default.
`draw-border-with-background false` keeps the focus ring and border at the window
edges, including for clients that retain their own decorations. Without this
rule, Niri can draw a solid rectangle behind a transparent window: the ring color
then tints its content and hides the wallpaper. `prefer-no-csd` alone does not
prevent this for every client. See the [Niri transparency FAQ](https://niri-wm.github.io/niri/FAQ.html#why-are-transparent-windows-tinted--why-is-the-borderfocus-ring-showing-up-through-semitransparent-windows).

Noctalia instead supplies its own shaped blur regions through
`ext-background-effect`; its bar and dock enable compositor blur by default.
Its layers and popups use `xray false` so the scene behind the shell remains
visible. Do not force full-surface blur on Noctalia: its transparent fullscreen
click shield would cover the workspace, and xray would replace the underlying
windows with wallpaper. Non-xray blur costs more when content underneath changes;
check actual performance on Torvalds.

Tiled windows use 94% opacity when active and 86% otherwise; floating
windows use 96% and 92%. The `is-active` matcher keeps the workspace's selected
window steady when a launcher takes keyboard focus. Firefox/Zen PiP stays
floating and fully opaque even while another window is active.

Ghostty uses an opaque client background and the ordinary Niri window opacity
above, including its text. On Torvalds, Ghostty 1.4.0 renders the Dawn background
white at 70% background opacity; opening the same configuration with
`ghostty --gtk-single-instance=false --quit-after-last-window-closed=true --background-opacity=1`
restores its cream color. This workaround retains Noctalia's dynamic palette and
avoids the affected client alpha path. A [similar upstream report](https://github.com/ghostty-org/ghostty/discussions/10296)
describes bright translucent backgrounds becoming white. Recheck background-only
transparency after a Ghostty update before restoring it; the current workaround
does not keep text fully opaque. The optional matrix's Hyprland session retains
its existing window opacity rules.

Zed selects the community-provided standard `Noctalia Dark` and `Noctalia Light`
variants. These retain different editor, sidebar, toolbar and tab backgrounds;
the Transparent variants erase several of those surfaces and flatten the UI.
Zed follows the ordinary Niri window opacity above, including its text.
A one-pixel active pane border uses the
theme's selected-border color to mark the editing area. Noctalia owns the
palette and theme updates; Doctor compares the selected standard variant's
opaque RGB background with the palette receipt. Configuration checks do not
prove the final contrast or rendered appearance on a particular wallpaper.

Zen's current community stylesheet explicitly paints opaque browser backgrounds.
It therefore uses the ordinary Niri window opacity; this change does not add
profile edits or CSS overrides to make websites transparent. Blur is visible
through translucent areas, while opaque content covers it.
Compositor-defined blur follows surface geometry, so client-drawn margins or
irregular shapes can show a blurred rectangle. After activation, verify windows,
panels, and popups in the actual Niri session, including a launcher, an unfocused
PiP, Ghostty with Helix/Yazi, and Zed in both light and dark modes. Configuration
validation alone does not prove the rendered effect or GPU cost.

Niri starts `apply-noctalia-community-themes` independently and in parallel.
This best-effort worker owns its small root initialization and cleanup plus the
bounded cache observation, forced `templates-apply` requests, and resulting
bootstrap status evidence. It never starts, supervises, or restarts Noctalia,
and its failure cannot block the shell's startup or continued operation.

The repository does not globally back up conflicting Home files: an ownership
collision stops activation and must be migrated explicitly. After rebuilding,
log out and enter Niri once so the direct shell process and
independent bounded community retry start. The apply command below is an
idempotent recovery action rather than a required normal-start step; use it when
verifying from Nushell:

```nu
noctalia msg templates-apply
$env.STARSHIP_CONFIG
open $env.STARSHIP_CONFIG | select palette palettes.noctalia
jj config get signing.behavior
```

The expected path is inside Noctalia's state directory and Jujutsu should report
`drop`. An old `~/.config/starship.toml.bak` is only migration history; inspect
and remove it manually when it is no longer useful.

There is no launch-time enforcement boundary for GUI settings. The separate
90-second first-fetch worker remains a temporary compatibility mechanism and can
be reduced or removed under the trigger recorded in
[ADR 0005](docs/adr/0005-use-reviewed-noctalia-community-theme-inventory.md).
The liveness and override decision is recorded in
[ADR 0017](docs/adr/0017-separate-noctalia-liveness-from-theme-maintenance.md).

## Editor and development tooling

The shared user capsule provides Helix, `nixd`, `nixfmt`, BasedPyright, Ruff,
`ty`, Flake8, and mypy on every host. These are host-local runtime tools: local editors use the
Neumann, Torvalds, or Turing copies, while a Zed Remote project uses the Orion copies. The same
capsule writes only Zed's cross-host language baseline and defaults its package
to `null`; the workstation role's development module adds the graphical client, fonts,
local UI behavior, and a direct PATH wrapper for those same tools. The wrapper
keeps local language servers independent of shell-environment capture, while
Orion's remote server uses its shared user PATH. This split follows Zed's real
client/server settings boundary rather than dividing settings by file type.

BasedPyright uses `all`, workspace diagnostics, and automatic import completion
as the personal fallback for loose Python files. Ruff is the only Python
formatter and import organizer. Zed keeps `ty` diagnostics off and uses it as a
secondary language server for Python-aware folding, including docstrings. A
Python repository must still put its actual checking and lint rules in
`pyproject.toml` (`[tool.basedpyright]` and `[tool.ruff]`), so CLI runs, Helix,
and Zed share one project contract instead of editor-specific copies. Flake8
and mypy are explicit CLI checks, not additional language servers; they add
closure size and consume CPU/RAM only when invoked, while BasedPyright and Ruff
remain the editor diagnostic authorities. Running all four on the same project
can duplicate diagnostics, so Flake8 and mypy are not attached to the editor
language-server list.

The graphical workstation role declaratively installs the Python Snippets and Python Auto-Doc Zed
extensions. Snippets are local editor data; Zed propagates Auto-Doc to Orion
when a remote project needs its PEP 257 completion server. Auto-Doc is an editor
convenience rather than a project contract: the extension follows the Zed
marketplace and downloads its own release binary, with the shared `nix-ld`
policy providing the NixOS compatibility boundary. Snippets are insertion aids,
not a typing policy; BasedPyright and Ruff still validate the resulting code.

Home Manager merges the declared Zed baseline into its mutable settings file at
activation. Nix is the semantic authority for declared keys and reasserts them
then; Zed owns undeclared keys and direct experiments between activations. A key
removed from Nix is not deleted from the mutable file automatically; retire such
a key once in Zed's settings UI. This key-and-time ownership contract is
recorded in [ADR 0003](docs/adr/0003-split-zed-settings-authority-by-key-and-time.md).

This repository tracks `.zed/settings.json` and `.helix/languages.toml` for
nixconf-specific option graphs. Their expressions evaluate the current
worktree instead of a hard-coded `~/nixconf`, and use the broader Torvalds
NixOS and integrated Home Manager graphs as the default editing lens. Zed
applies project settings only after the worktree is trusted. Try local editor
changes in the current Jujutsu change; promote a value into Home Manager only
after it proves to be a stable cross-project default. `nix flake check` remains
the whole-repository contract for all four hosts.

Helix keeps its stable editing behavior in the shared capsule. The graphical
workstations select the Wayland clipboard provider; Orion uses an OSC 52 provider so Space-y and
Space-p cross the SSH terminal boundary. Ghostty prompts before allowing a
remote clipboard read.

The formatter processes one Nix file at a time. Use `nix fmt -- flake.nix` for
an individual file; the formatting check in `nix flake check` walks the whole
repository safely.

All hosts integrate direnv with Nushell and nix-direnv so entering this
repository can realize the existing default dev shell. Approval remains
explicit after a clone or `.envrc` change:

```nu
direnv allow
```

The checked-in `.envrc` disables nix-direnv's last-known-good fallback before
calling `use flake`: a broken current dev shell is an error, not a silently
successful older environment. On a cache refresh, nix-direnv also runs
`nix flake archive` to retain the whole flake input graph, including system
inputs unrelated to the dev shell. A cold cache can therefore download those
sources as well as the development tools; it does not build all host systems.
The weekly `nh clean` uses `--no-direnv` to preserve project GC roots and avoid
collecting these caches between visits. New input revisions and manually
removed caches still require fresh downloads. Retired checkouts retain their
cached environment until their `.direnv` directory is removed; normal GC can
then reclaim paths that have no other roots.

Jujutsu uses Watchman as its filesystem-monitor backend on all hosts. The
backend lets `jj` ask for changed paths instead of rescanning a large working
tree on every snapshot. Watchman starts a per-user persistent service when a
repository is first watched, so its cost is a resident process plus memory for
the watched directory tree and kernel inotify watches; there is no honest fixed
RAM number because it depends on the cloned repository and other watches. The
official Watchman guidance calls out `max_user_instances`, `max_user_watches`,
and `max_queued_events` as the relevant Linux limits and notes that overflow
causes an expensive recrawl. See [Jujutsu's Watchman configuration](https://docs.jj-vcs.dev/latest/config/#watchman)
and [Watchman's Linux limits](https://facebook.github.io/watchman/docs/install#linux-inotify-limits).

`fsmonitor.watchman.register-snapshot-trigger = false` is deliberate. Setting
it to `true` would make Watchman trigger background `jj` snapshots on file
changes, adding wakeups, metadata writes, and concurrency with explicit jj
commands. The backend still accelerates explicit snapshots while the working
change remains the experiment boundary. If automatic snapshots become a
separate requirement, enable that trigger only after measuring its operation
and memory cost.

Use `jj debug watchman status` to inspect the integration. Watchman is intended
for local filesystems; its upstream documentation warns that remote or
distributed filesystems can behave poorly.

## Change workflow

A Jujutsu working change is the experiment boundary. Routine configuration
work never updates inputs implicitly.

```nu
nix fmt -- path/to/file.nix
nh os build   # build without activation
nh os test    # activate without changing the boot default
nh os switch  # persist an accepted configuration
```

The [periodic input review](docs/input-updates.md) evaluates a separate candidate
lock every three days and reports an adoption recommendation. It does not deploy
or advance the accepted bookmarks automatically.

Use only the stage needed. Update inputs in a separate change so cache misses
and failures keep one cause:

```nu
jj new -m "Update noctalia"
nix flake update noctalia
nh os build
nh os test
```

Run `nh os switch` only after accepting the update. Do not add a permanent
`experimental.nix` or a second Home Manager activation path: experiment in the
canonical file, then abandon or refine the JJ change.

## Boundary rules

- Repeat selection facts in host manifests; hide their implementation and
  invariants in the narrowest concrete capability.
- Prefer valid-by-construction composition over defensive assertions. Assertions
  are reserved for relationships between independently owned values, especially
  security and recovery boundaries.
- Personal applications and behavior belong to Home Manager. System services,
  hardware support, global trust, and recovery tools belong to NixOS.
- Nix may own a generated policy or template while a runtime theme provider owns
  its mutable projection. For a shared mutable file such as Zed settings,
  ownership is instead disjoint by semantic key and effective time: Nix
  reasserts declared keys at activation and the application owns the rest.
- Keep `system.stateVersion` and `home.stateVersion` with the deployment that owns
  their migration history. Do not update them as part of a channel upgrade.
- Do not add a reusable option interface until a second real consumer exposes a
  stable degree of freedom. An established public contract, a security or
  ownership boundary, or costly irreversibility may justify an earlier boundary
  when its prevented failure and review trigger are recorded.
- Declare proven invariants while preserving a direct mutable surface for cheap
  experiments; promote repeated choices into the narrowest stable owner.
- Treat evaluated Nix and runtime observation as current facts, the
  [handbook](docs/README.md) as method, and [ADRs](docs/adr/README.md) as accepted
  project decisions. Repair drift instead of letting one surface silently
  impersonate another.

## Validate

```nu
nix flake check --keep-going
nu scripts/doctor.nu                 # infer the current host
nu scripts/doctor.nu --host neumann # select the migrated desktop
nu scripts/doctor.nu --host orion   # select Orion; reject a known-host mismatch
nu scripts/doctor.nu --host turing  # select the GX701GX workstation
```

`nix flake check` builds all four hosts, checks formatting and doctor syntax,
compares the Zed and Helix nixd project expressions, verifies the derived Orion
access contract, and exercises invalid compositions against their owning
assertions.

The doctor accepts `auto`, `neumann`, `orion`, `torvalds`, or `turing` and is read-only. `auto` uses
the observed short hostname and fails when it is unknown. An explicit selector
is allowed in a recovery or container context with an unknown hostname, but a
known host mismatches and an invalid selector fail immediately. Results are `PASS`,
`FAIL`, `SKIP` for a check that does not apply, or `UNPROVEN` when mutable or
external state cannot be established. It exits 1 for any failure, 2 when only
unproven results remain, and 0 otherwise. Neither `SKIP` nor `UNPROVEN` is
reported as success.

Common observations cover Python, Helix Nix tooling, `NH_FLAKE`, repository
ownership, Jujutsu policy, failed user units, and the Tailscale daemon,
`BackendState`, and self hostname. An unenrolled node or one awaiting external
machine approval is `UNPROVEN`, not a successful connection. Torvalds adds its
1Password, SSH, suspend, fingerprint, and Noctalia effective-state and theme observations.
Turing adds the same workstation checks but skips fingerprint enrollment
because GX701GX has no declared fingerprint capability. Neumann applies the
same graphical checks, skips fingerprint and laptop power checks, and leaves
its first real activation as deployment evidence. Orion adds the
forwarded agent, mutable Obsidian provider and setup, exact SecondBrain mapping,
user-manager linger, the user service and its sole explicit continuous-sync
process. It also observes the launch broker, Serve unit, exact `/` and `/launch`
proxy mappings, and absence of enabled Funnel entries. Missing external
Tailscale enrollment or one-time MagicDNS/HTTPS consent remains `UNPROVEN`;
runtime drift after those prerequisites is a failure. Remote replication
freshness remains `UNPROVEN` because the provider has no stable last-success
contract. These are boundary observations, not proof of complete end-to-end
health. The canonical checkout path is `~/nixconf`, matching `NH_FLAKE` on all
hosts.

The doctor never applies templates, enrolls a fingerprint or Tailscale node,
changes Serve/Funnel state, performs HTTPS consent, logs into Obsidian, starts a
service, or restarts a process. After inspecting a failure or unproven
prerequisite, use the narrow recovery command documented in the relevant
section above, then rerun the doctor in a fresh real host session. Runtime
validation must still be performed after activation; this document does not
claim that those checks have already passed.
