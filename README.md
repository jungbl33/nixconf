# nixconf

Personal NixOS configurations for five machines. The Windows host `ritchie`
is an external tailnet peer rather than a NixOS configuration.

| Host | Nixpkgs / User Env | Deployment |
| --- | --- | --- |
| `orion` | unstable / Hjem | Headless remote server |
| `vega` | unstable / none | Headless storage, Attic cache, backup, and mail VPS |
| `neumann` | unstable / Hjem | Intel/NVIDIA Niri + Noctalia desktop |
| `torvalds` | unstable / Hjem | Niri + Noctalia workstation |
| `turing` | unstable / Hjem | GX701GX Niri + Noctalia workstation |

The shared club NixOS host `grimoire` is managed externally as a standalone
Hjem profile (`hjemConfigurations."jungblee@grimoire"`, defined in
`hjem/grimoire.nix` atop `hjem/base.nix`) synced by Vega's morning build.

Workstations select `pkgs.linuxPackages_latest` from the unified
`nixos-unstable` pin (following the latest stable kernel series rather than a
permanent 7.x pin). Kernel and matching NVIDIA module changes take effect after
an approved deployment and reboot.

## Onboarding and recovery

**Torvalds on this experimental topic requires [the Btrfs migration](docs/btrfs-preservation-migration.md).**
Keep the ext4 deployment pinned until the SSD has been migrated. Running
`nh os switch` from this topic on ext4 can leave the machine unbootable.

Declarative Nix builds and switches cover packages, services, and policy; follow
these four stages to complete non-declarative setup on a new or recovered host:

1. **Install or switch**: mount filesystems and run `sudo ./install <host>` on a
   fresh machine (`orion`, `vega`, `neumann`, `turing`; Vega's
   kexec bootstrap uses `.#packages.x86_64-linux.vega-bootstrap-disk` so `/dev/vdb`
   `/srv` is formatted only when blank), or `nh os switch` on an existing host
   (rebooting first if kernel/NVIDIA changed).
2. **Run host-scoped CLI setup**: execute `host-setup` to list only the
   `host-setup-*` commands enabled on this machine, run `host-setup status`
   (`--status`) to inspect every enabled command at once (or
   `host-setup <name> --status`), and run `host-setup <name>` (with `--help` for
   command flags and post-CLI notes).
3. **Complete remaining GUI/external steps**: follow the chronological checklist in
   [docs/onboarding.md](docs/onboarding.md) (`host-setup ai`, `host-setup gh`,
   `host-setup onepassword` / `host-setup gui-apps`,
   T3 desktop sign-in + `host-setup t3-connect` / `host-setup t3-link`, Tailscale
   exit-node approval, Torvalds BIOS/firmware, and any active
   feature module post-steps).
4. **Verify**: run `nu scripts/doctor.nu` in a fresh session on Orion and the
   graphical workstations (on Vega, which omits Hjem and Nushell, use
   `sudo host-setup status`) and repair any remaining `FAIL` or `UNPROVEN`
   prerequisites.

## Architecture

The repository uses explicit host manifests, one exact persona role, and
concrete host capabilities:

- `flake.nix` owns input versions, channel pairing, external module binding,
  host construction, and whole-system checks.
- `hosts/<name>/default.nix` is an auditable bill of materials. Hardware facts,
  deployment history, host policy, and enabled capabilities remain visible there.
- `users/jungblee/default.nix` atomically provides the system account and the
  shared Hjem environment across Orion and the three workstations.
  Codex, Antigravity CLI, and Claude Code are installed here from Numtide's
  pinned agent package set. Orion's host-local T3 capsule separately owns its
  persistent user service, and Vega declares a lean bash account directly in
  `hosts/vega/default.nix` without Hjem or AI CLIs.
- `roles/jungblee-workstation/` is Jungblee's exact graphical persona, not a
  generic workstation interface. It pairs the NixOS and Hjem session
  and explicitly selects Niri, Noctalia, Luciole, Zen, Ardia, Obsidian, Zed, the
  1Password signer, and Orion access without exposing their private assembly.
- `hosts/torvalds/fingerprint.nix` owns the host's biometric authority. It uses
  the role's Noctalia lockscreen but remains a separate Torvalds selection.
- `profiles/workstation/{gaming,package-search}.nix` are the shared
  unstable-workstation policies selected by Neumann, Torvalds, and Turing.
  Torvalds' and Turing's `memory.nix` and `power.nix` modules remain host-local
  because hardware, firmware, storage, and power behavior are independent
  change axes. Neumann keeps its discovered physical swap and does not inherit a
  laptop tuning policy without hardware-specific evidence.
- `profiles/baseline.nix` is the common operator baseline across all five hosts.
  Orion and the three workstations explicitly select `profiles/nix-ld.nix`
  (Vega omits it); the SSH daemon policy (`profiles/sshd-policy.nix`) is
  selected by the two server hosts, Orion and Vega.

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

### Feature-local configuration

The shared layout keeps configuration choices in the host and Home manifests
and collects implementation details by feature. See
[ADR 0020](docs/adr/0020-trial-feature-local-configuration.md) for the reasoning behind this layout.

Start with the manifest for the scope you want to change:

| Question | Starting point |
| --- | --- |
| Which capabilities does a machine select? | `hosts/<name>/default.nix` |
| Which interactive CLI tools are shared across Orion and workstations? | `hjem/base.nix` and `hjem/jungblee.nix` |
| Which desktop applications and integrations are selected? | `home/workstation.nix` |
| Where are Ghostty's settings, service and theme connection? | `home/apps/ghostty.nix` |
| Where are local Zed and shared language settings? | `home/apps/zed/desktop.nix` and `home/apps/zed/base-settings.nix` |
| Where are compositor behavior, shell startup, and theme bootstrap? | `home/desktop/niri.nix`, `noctalia.nix`, and `theme/` |
| Where are OS + Niri vertical policies (browser, 1Password, input method)? | `roles/jungblee-workstation/{browser-vault,onepassword,input-method}.nix` |
| Where are Orion's persistent capabilities? | `hosts/orion/t3/` and `backup.nix` |
| Where are Vega's storage, cache, backup, and mail services? | `hosts/vega/{attic,morning-build,restic-server,mail}.nix` and `bootstrap-disk.nix` |
| Where are package sources, validation, and host diagnostics? | `flake.nix`, `checks/default.nix`, and `scripts/doctor.nu` (`scripts/doctor/`) |

App modules keep their package selection, settings and integration together.
Small installation-only choices remain directly visible in the manifests.
The shared interactive layers live in `hjem/base.nix` (persona-neutral) and
`hjem/jungblee.nix`, while graphical selections live in `home/workstation.nix`,
app implementations in `home/apps/`, and compositor/shell integration in
`home/desktop/`. The account and persona keep their selection authority. See the
[Home layout](home/README.md) for the Hjem/desktop entry contracts and layout
navigation tradeoffs.
Common palette generation, toolkit endpoints and shared language policy each
retain their own authority. File order is not an execution schedule; existing
module merge order, service dependencies and template indices remain significant.

Use Nix's evaluated lists when you need the complete installation set:

```sh
nix eval --json .#nixosConfigurations.torvalds.config.hjem.users.jungblee.packages --apply 'packages: map (p: p.name) packages'
nix eval --json .#nixosConfigurations.torvalds.config.environment.systemPackages --apply 'packages: map (p: p.name) packages'
```

These are declared package lists, not evidence of activation on a running host.

### Shared workstation device services

Neumann, Torvalds, and Turing use the same NetworkManager/systemd-resolved,
Bluetooth, PipeWire/WirePlumber, UDisks2/GVfs, and fwupd configuration from
`roles/jungblee-workstation/system.nix`. NetworkManager keeps running until the
switch's restart phase, and Bluetooth controllers are enabled on boot. Disk
and file-manager integration runs through UDisks2 and GVfs without requiring a
GNOME desktop. fwupd makes firmware updates available (ordered after Polkit, with the hourly
`fwupd-refresh` timer disabled so transient LVFS/network errors cannot break
switches) and does not install them automatically.

GPU/PRIME selection, extra firmware, kernel tracks, swap, power policy, and
biometrics remain host-specific. SSH servers remain disabled on workstations;
Tailscale enrollment and account passwords remain per-machine setup, not shared
credentials. These declarations do not prove a Bluetooth adapter is detected or
a device has paired successfully on a running host.

### Ephemeral guest account and Wi-Fi helper

Neumann, Torvalds, and Turing declare a passwordless, disk-backed ephemeral
`guest` account (`roles/jungblee-workstation/guest.nix`) intended for lending
a workstation locally without spending laptop RAM on a `tmpfs` home:

- **Login & lifecycle**: `guest` has a locked password (`!`) and is admitted
  only through local `greetd` / Noctalia Greeter (`pam_succeed_if.so`). TTY
  `login`, `su`, `sudo`, `sshd` (`DenyUsers`), and lockscreens reject `guest`.
  The guest home survives logout and is emptied only by a reboot, so **reboot
  between borrowers**.
- **Boot reset**: declarative `systemd-tmpfiles` rules marked `!` run at boot and
  are skipped by `nh os switch`. On every workstation they delete guest journals,
  AccountsService entries, and persisted `/var/lib/hjem` guest state, and
  `NetworkManager.service` removes saved `user:guest` profiles before its first
  start. Turing and Neumann keep their root, so they also empty `/home/guest` and
  all of `/tmp` (including the owner's files there). Guest files in `/var/tmp`
  remain until systemd's normal age-based cleanup. Migrated Torvalds deletes its
  disposable `@root` subvolume (which holds `/home/guest`, `/tmp`, and `/var/tmp`)
  and creates a fresh `@root` directly in initrd while keeping `/home/jungblee` on
  its own durable `@home` subvolume, leaving no archived guest roots behind.
- **Isolation**: `guest` has no `extraGroups`, `autoSubUidGidRange = false`, no
  `nix-daemon` access (`nix.settings.allowed-users = [ "root" "jungblee" ]`),
  no `/run/tailscale` access (`setfacl` + `tmpfiles` `u:guest:---`), Polkit
  denial of self-linger, AccountsService edits and
  `org.freedesktop.NetworkManager.wifi.share.{open,protected}`, no core dumps, and an
  `nftables` `guest-isolation` table blocking `tailscale0` and tailnet CIDRs
  (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`) on both `output` and `forward`, plus
  default-deny loopback on `output` except `systemd-resolved` DNS
  (`127.0.0.53:53`). Its Hjem Niri + Noctalia session
  exposes only Ardia, Ghostty, Luciole, Helix, and basic media controls (no
  1Password, Tailscale, AIs, mail, or lockscreen).
- **Noctalia Wi-Fi helper** (`home/desktop/noctalia-wifi-helper/`):
  - In `guest`'s session, the bar replaces Noctalia's built-in `network` widget
    with `jungbl33/wifi-helper:wifi` (`memory_only = true`), creating strictly
    in-memory (`save no`, `connection.permissions user:guest`) Wi-Fi profiles
    via `nmcli` + `0600` `passwd-file`.
  - In `jungblee`'s session, Noctalia's built-in `network` widget stays
    untouched, and `Super+S` -> `More` -> `f` toggles
    `jungbl33/wifi-helper:wifi-panel` on demand for 42 campus 802.1X
    (`802-1x.system-ca-certs=no` opt-in, default-verified elsewhere) or
    temporary memory-only connections.

`workstation-guest-contract` verifies evaluation invariants, Noctalia plugin
lint/config validation, `wifi-helper.py` `nmcli` behavior, the boot-only tmpfiles
rules, and the keyfile sweep. `preservation-contract` runs root reset
against mocked Btrfs commands. Neither proves a real reboot, `greetd`
login, `nftables`/ACL runtime isolation, or physical 42 campus 802.1X
association until verified on a workstation.

### Browser picture-in-picture

Firefox and Zen windows with app IDs ending in `firefox` or `zen` and the title
`Picture-in-Picture` or `화면 속 화면` open as floating windows. This local rule belongs to the
base workstation configuration and remains enabled independently of optional
shared application exception data. Verify placement with a newly opened PiP
window after activation.

### Niri floating windows

Niri imports the released [COSMIC floating exceptions](https://github.com/pop-os/cosmic-comp/blob/master/data/tiling-exceptions.ron)
from the pinned Nixpkgs source. These rules affect placement only. Includes are
applied in order, so a later local rule can set `open-floating false` to tile
a matching app. Firefox and Zen picture-in-picture use the rules above.

`niri-float-ctl` and `niriusd` handle what Niri's own floating layer does not.
The Float (`Super+F`) and PiP (`Super+P`) menus run it on the active window:

| Menu keys | Action |
| --- | --- |
| `F F` | Float the window, or return it to tiling. A window floated for the first time gets `60% × 70%` of the screen and a place that does not cover other floats |
| `F Tab` | Switch focus between floating and tiled windows |
| `F H` | Hide or show the ordinary floats of the current workspace. PiP and drawer windows stay as they are. Floats whose workspace has closed return to the current one |
| `F R` | Reset the size of a float, the default width (⅔) and height of a tiled window, or the size and corner of a PiP |
| `F Q W / A S` | Move the float to a corner (stays open to compare corners); the four keys are laid out like the screen |
| `F D` | Open or close the drawer, the `niriusd` scratchpad shared by all workspaces |
| `F T` | Put the window into the drawer, or take it out to the current workspace. PiP windows cannot be stashed |
| `P R` | Reset PiP to its default size in the bottom-right corner |
| `P Q W / A S` | Move PiP to a corner and keep its size (stays open to compare corners) |
| `P H` | Hide or show PiP |
| `P Tab` | Switch focus between PiP and the other windows |

PiP windows follow the active workspace. Tiling a PiP window ends that; a
follow policy set by hand on any other window is kept.

An input update can change the imported matches. Inspect the generated KDL with
`nix build --no-link --print-out-paths .#checks.x86_64-linux.niri-window-rules`.
The build validates the generated rules with Niri and bundles the source data.
Check window placement in the compositor when a change affects a used app.
Niri and COSMIC can match missing window attributes differently.

### Shared Niri keyboard workflow

Neumann, Torvalds, and Turing share this keymap. A few reflexes are direct keys;
everything else is in single-page menus, so nothing has to be memorized. **Super+/**
opens all of them, and `?` there lists the direct keys.

All keys in this table include **Super**. Workspace numbers are positions on the
current monitor, not permanent workspace identities.

| Keys | Action |
| --- | --- |
| `Super` (release alone) | Toggle the overview; type there to launch an application |
| `Space` | Application launcher |
| `/` | All commands |
| Left/Right or `H/L` | Focus the column in that direction, then the next monitor at the edge |
| Up/Down or `K/J` | Focus the window above/below, then the next workspace at the edge |
| `Shift` + the same keys | Take the column (left/right) or the window (up/down) along |
| `1..9`, `Shift+1..9` | Focus that workspace, or send the window there |
| `Page Up`, `Page Down` | Focus the workspace above/below |
| `Tab` | Return to the previous workspace |
| Wheel, `Shift`+wheel | Focus the next workspace, or the next column |
| `` ` ``, `` Shift+` `` | Recent windows of the current application |
| `Return`, `B`, `Shift+B` | Terminal, Zen Browser, Little Zen quick lookup |
| `Q`, `Z` | Close the window, zoom (maximize) the column |
| `V` (hold) | Voice push-to-talk: unmute the microphone while held, also on the lock screen |
| `Escape` | Lock |
| `Ctrl+Escape` | Toggle application shortcut inhibition; an application cannot inhibit this key itself |

**Alt+Tab / Alt+Shift+Tab** switch between all recent windows. **Print** takes a
screenshot without closing open menus and tooltips. Volume, brightness, and
playback keys work on the lock screen and while an application inhibits
shortcuts. Turing, whose volume keys are disabled in `hosts/turing/input.nix`,
uses `Super+=`, `Super+-`, and `Super+Backspace` (mute) instead.

| Menu | Contents |
| --- | --- |
| `Super+A` Apps | Role-first daily apps: Terminal (Ghostty), Browser (Zen), Editor (Zed), Files (Luciole), Mail (aerc), Chat (Beeper), Notes (Obsidian), Agenda (Aven) |
| `Super+M` Move | Columns, windows, joining and splitting, swapping, tabs, new workspace, monitors, workspace order |
| `Super+R` Resize | Width and height steps, ⅓ · ½ · ⅔ (default) · full, fullscreen, windowed fullscreen, center, reset to default |
| `Super+F` Float, `Super+P` PiP | See [Niri floating windows](#niri-floating-windows) |
| `Super+C` Capture & Cast | Screenshots, annotation, live drawing, color picker, screen-share target |
| `Super+S` System | Clipboard, notifications, quick settings, Do Not Disturb, keep awake, sleep, power, settings |

A menu closes after its action. Rows marked `↻` keep it open because pressing the
key again does something more; `Esc` or `Enter` ends those pages. Pressing the
same menu key again closes it, pressing another `Super+<key>` switches menus, and
`Super+arrows` or `H/J/K/L` moves focus across windows while a sticky menu stays
open. `Backspace` goes up one page. In Move and Resize, `H/J/K/L` work like the
arrows.

`home/desktop/niri.nix` defines each menu once and derives both the page in
`Super+/` and its direct `Super+<key>` binding from it. Two wrappers support
them: `niri-which-key` toggles/replaces an open menu and merges Noctalia's live
three-color palette template onto the Nix-managed menu config, and
`niri-which-key-capture` waits until the menu has disappeared before a capture
starts. `home/desktop/wlr-which-key-v3.patch` closes a menu that loses keyboard
focus, tolerates the Super key that opened it, and adds the `label` and `hidden`
entry fields.

Workstations use NixOS's built-in `programs.niri` with `pkgs.niri` (26.12+) for
animated cross-workspace window movement, the bare-`Super` release overview,
press/release binds (used by push-to-talk), and the `GlobalShortcuts` portal
via `xdg-desktop-portal-gnome`. `home/desktop/niri.nix` validates the generated
`config.kdl` at build time via `niri validate -c`.

A Niri column can hold several windows, stacked or as tabs; browser tabs are a
different object. Joining, swapping, and tab display do nothing to floating
windows. Width is shared by a tiled column, while height follows its split/tab
allocation and application size constraints. Maximizing or fullscreening a
member of a split column can separate it into another column; leaving that state
is not a general layout undo.

After activation, exercise split and tabbed columns, floating windows, the
menus, and a second monitor. Check `Super+Ctrl+Escape` in a remote application.
Generated configuration checks cannot prove keyboard ergonomics or compositor
behavior in the running session.

### Boot and shutdown display

Torvalds, Turing, and Neumann use the [Bootvine display](docs/bootvine.md)
to show systemd jobs during boot and shutdown.

### Workstation idle actions and Neumann host notes

All three workstations share Noctalia's native idle baseline in
`home/desktop/noctalia.nix`: lock after 10 minutes and turn off the display
after 11 minutes, with a 2-second pre-action fade and no separate idle daemon.
Per-host suspend overlays remain host-local:

- **Neumann**: adds `lock-and-suspend` at 15 minutes and shortens locked-session
  timers so a locked session turns off the display after 1 idle minute and
  suspends after 5 idle minutes (including after manual locking).
- **Torvalds**: adds `lock-and-suspend` at 15 minutes (`hosts/torvalds/default.nix`).
- **Turing**: keeps the shared lock and display-off defaults without a
  declarative idle suspend step (`hosts/turing/default.nix`).

Active idle inhibitors, including Noctalia's caffeine mode, can postpone these
actions. Noctalia's mutable settings can override these declarative defaults;
inspect them if the running behavior differs.

`hosts/neumann/` retains the machine's root/boot/swap UUIDs, Btrfs root
subvolume, Intel CPU and non-PRIME NVIDIA configuration, systemd-boot, the
25.05 state-version history, latest-kernel track, and `enp5s0` DHCP networking.
It deliberately leaves game-server, Steam Remote Play, LAN transfer, and
dedicated-server firewall exceptions closed; add only the smallest current
service boundary after naming its consumer and trust scope.

### Roblox on Neumann (Sober)

Neumann enables NixOS' standard Flatpak support and reuses the workstation's
Wayland portals. After activating that configuration, run `host-setup sober`
(`host-setup-sober`) as `jungblee` without `sudo` to install the official
[Sober Flathub package](https://vinegarhq.org/Sober/Installation.html) (pass
`--status`, `--update`, or `--force` as needed):

```sh
host-setup sober
# Equivalent underlying Flatpak steps:
# flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
# flatpak install --user flathub org.vinegarhq.Sober
```

Launch **Sober** from Noctalia's application launcher or run
`flatpak run org.vinegarhq.Sober`. On first launch, keep **Automatic** selected
for Roblox installation, then sign in. If the launcher does not list Sober,
log out and back in to pick up Flatpak's desktop export paths.

Sober and its runtimes are Flatpak-managed, not pinned by `flake.lock` or
installed during NixOS/Hjem activation. Run `flatpak update --user`
to update them, including matching NVIDIA runtime extensions after a driver
update. No global sandbox overrides, custom install services, or additional
flake inputs are needed. Sober is an unofficial, experimental Roblox runtime;
Roblox updates can affect compatibility.

## 1Password desktop, CLI, and SSH integration

Neumann, Torvalds, and Turing use NixOS' native 1Password modules. They install
the desktop app and the `op` CLI, create the setgid wrappers required by
1Password's Linux authentication protocol, and grant Jungblee the matching
Polkit policy. The graphical compositor starts the desktop app exactly once.
Niri exports `OP_BIOMETRIC_UNLOCK_ENABLED=true`; Ghostty's user service receives
the same value explicitly, so a fresh graphical terminal can authorize `op`
through the unlocked desktop app. Orion installs only the plain CLI; it has no
local app integration variable, or 1Password SSH-agent socket.

The app keeps its account and security preferences in proprietary mutable
state, so run `host-setup onepassword` (or `host-setup onepassword --status`)
after activating a workstation and complete these one-time settings:

1. Open and unlock 1Password.
2. Under **Settings → Security**, enable **Unlock using system authentication**.
3. Under **Settings → Developer**, enable **Integrate with 1Password CLI** and
   **Use the SSH Agent**.
4. Keep 1Password in the system tray, but leave its own **Start at login**
   disabled because the compositor owns startup.
5. Confirm in `host-setup onepassword --status` (or a new Ghostty window with
   `op --version` and `op signin`) that approval is requested through the desktop app.

On Orion, add the account once with Orion's `host-setup onepassword`
(`host-setup-onepassword`, which runs `op account add` idempotently). `op-login`
then signs in and keeps the session in the current Nushell:

```nu
host-setup onepassword
op-login
```

Local graphical clients point at `~/.1password/agent.sock`; remote SSH sessions
continue to use their forwarded agent. This separation prevents a workstation's
local socket and CLI preference from replacing the remote session's authority.

Jujutsu keeps working-copy mutations independent of that interactive signer:
local commits drop signatures during rewriting, and `jj git push` signs the
outgoing mutable commits as the publication boundary. Use `jj git push` rather
than a direct `git push`, which cannot enforce Jujutsu's sign-on-push policy.

All four hosts configure
`revsets.git-sign-on-push = '~signed() & mine() & (::bookmarks(exact:"main") | ::bookmarks(exact:"master") | ::bookmarks(exact:"trunk") | bookmarks())'`
to sign unsigned outgoing mutable commits on primary branches (`main`, `master`,
`trunk`) and any pushed bookmark tips authored by this user while keeping
`signing.behavior = "drop"` for local edits and avoiding re-signing deep
unmerged topic stacks on push. The
[upstream migration](https://github.com/jj-vcs/jj/blob/v0.47.1/CHANGELOG.md)
defines the revset form introduced in jj 0.47.1. When publishing `main` after
an unsigned integration bookmark already uploaded those ancestors to `origin`,
run `jj push-main` so `main@origin..main` is signed before `main` moves.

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

## Applications and command-line tools

Codex, Antigravity CLI, and Claude Code are user capabilities on every host. Their packages,
along with fleet-wide T3 Code, come from the separately pinned
`numtide/llm-agents.nix` input. Numtide tests this input against its own
`nixpkgs-unstable` graph, so this repository intentionally does not make that
input follow the root flake's `nixpkgs`. The root flake projects the already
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
sudo ./install turing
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

Workstation Ghostty uses the regular `nixos-unstable` package. Its launchers,
service and theme consumers follow `programs.ghostty.package`; the baseline
terminfo selection remains host-local.

Ghostty starts Nushell directly so its upstream integration can wrap interactive
SSH with `ssh-env,ssh-terminfo`, including connections to unmanaged hosts. Nushell
loads Hjem's session environment itself; SSH's Bash-to-Nushell login
path stays in place. Ghostty installs missing remote terminfo when possible and
falls back to `xterm-256color` if it cannot. Forwarded color/terminal metadata
still requires the remote SSH server to accept those variables. Scripts, Git,
SCP and other programs that invoke SSH directly do not use this shell wrapper.
Place workstation Nushell environment customizations in
`xdg.config.files."nushell/env.nu"` because Hjem manages `env.nu`.

Noctalia uses its pinned `noctalia/cachix` flake package (like Luciole), keeping
its Hjem module and runtime binary aligned and fetching prebuilt
binaries from `noctalia.cachix.org`; update `noctalia` alongside `nixpkgs` when
glibc advances. Noctalia Greeter stays on the workstation Nixpkgs release
package so login remains aligned with the system Mesa/NVIDIA graphics ABI and
the official NixOS binary cache, while its upstream flake input supplies only
the NixOS module. Initrd `*-modules-shrunk` derivations select and copy the
required kernel modules rather than recompiling the kernel.

### Rex on Orion

Orion enables the official Rex Linux server through its upstream NixOS module.
The `rex` flake input tracks the preview release and follows the root Nixpkgs.

The owner's iPhone beta client connects through Orion's existing Tailscale
enrollment and HTTPS at:

```text
https://orion.tail40b338.ts.net:7297
```

After an approved activation, turn on Tailscale on the iPhone, sign in as the
same owner allowed in `services.rex.loginServer.accounts.jungblee.principals`,
and enter this URL in Rex's remote server address field. The login server
selects `jungblee` by default. If the tailnet policy restricts Orion to TCP 443,
extend the existing owner-to-Orion grant to include TCP 7297. Account enrollment
and tailnet policy remain operator state.

The official login server verifies Tailscale identity, opens a PAM login
session and starts the terminal server as `jungblee`, with the existing home
and login shell. Only the exact owner principal is admitted; root, wildcard and
anonymous account grants are absent. The module installs the CLI, terminfo and
SSH fallback globally. There is no separate Hjem Rex service.

The module owns `rex-login-server.service` and `rex-tailscale-serve.service`.
It maps HTTPS 7297 to a dedicated Unix socket. Keep other Serve mappings
intact when maintaining this port. Orion's tailnet needs MagicDNS and HTTPS.

Use `systemctl status rex-login-server rex-tailscale-serve` and
`tailscale serve status` to check the 7297 mapping.
Connect from the iPhone, verify `id -un` is `jungblee`, the home and Nushell/PATH
are correct, then close and reopen the app and reattach the same terminal.
After the account server exists, `rex --autostart=false ls` on Orion should
show the same sessions; verify this before treating local and phone work as
one server. SSH agent forwarding is not automatically inherited by an iPhone
Rex session; Git authentication and the existing signing policy need separate
confirmation.

The [upstream login-server lifecycle](https://www.superlogical.com/rex/docs/linux/login-server)
keeps account servers alive when the login controller restarts or upgrades;
each account server keeps its current binary until its sessions end. Package
and configuration checks do not prove an actual iPhone connection or PAM login.

### Aven on Orion and workstations (experiment)

`exp/aven` installs headless `aven` from the existing `llm-agents` input on
Orion, installs the prebuilt GPUI `aven-desktop` package
(`roles/jungblee-workstation/aven-desktop.nix`, which embeds the `aven`
CLI/TUI/MCP and launches the GUI when opened from the desktop launcher without
a terminal) on Torvalds, Turing, and Neumann, and declares Orion's private
end-to-end encrypted sync server (`hosts/orion/aven.nix`).

To try Aven locally without configuring sync, press **Super+A**, then **A** or open
**Aven** from the Noctalia launcher on a workstation, or run `aven demo` /
`aven` in a terminal on any host. To enable private Tailscale-only HTTPS sync
through Orion (`https://orion.tailscale.jungbl33.com`, resolving to Orion's
Tailscale IP `100.96.78.10`), use the host-scoped `host-setup aven`
(`host-setup-aven`) wrapper or run the underlying commands directly:

```sh
# On Orion (as jungblee; supports --status, --join, and --force)
host-setup aven
# Equivalent underlying steps:
# aven server setup --url https://orion.tailscale.jungbl33.com
# sudo systemctl start aven-server
# systemctl status acme-orion.tailscale.jungbl33.com caddy aven-server

# On the first client device (using the one-hour setup invitation; supports --status, --join, --invite, --daemon-only, --force)
host-setup aven
# Equivalent underlying steps:
# aven sync setup
# aven config set sync.enabled true
# aven daemon install

# Add laptops or the iOS/Android Aven app (keep Tailscale enabled on the phone)
host-setup aven --invite
# Equivalent underlying command:
# aven sync invite

# Join an additional NixOS workstation (or refresh only the daemon with --daemon-only)
host-setup aven --join
# Join Orion's own client DB for T3 agents (aven is on Orion T3 PATH; synced by aven-sync)
host-setup aven --join
```

`aven-server.service` is gated by
`ConditionPathExists=/home/jungblee/.local/state/aven/server/sync-server.sqlite`
and binds loopback `127.0.0.1:3746` only. Orion reuses the shared
[Tailscale HTTPS](#tailscale-https-tailscalejungbl33com) ACME, Caddy, and
`tailscale0`-only firewall baseline (using `hosts/orion/tailscale-cloudflare-dns.age`
on `main`) while overriding the root virtual host with
`reverse_proxy http://127.0.0.1:3746`. Port `3746` remains loopback-only and
closed in the firewall.

The sync server holds only client-encrypted data and is not a backup; keep local
backups (`aven backup`) separately. Package and configuration checks do not prove
live ACME certificate issuance, TLS handshakes, sync, mobile pairing, Cloudflare
Tunnel reachability, Grok Bot MCP calls, or the desktop reminder daemon. Removing
`exp/aven` from the composition removes the package and Orion units while leaving
local SQLite databases under `~/.local/state/aven` for user review.

### T3 Code on Orion

Orion's T3 desktop owns the backend and native browser in its LightDM/Xfce
session. It uses the persistent Default profile, encrypted login keyring, and
the Codex, Antigravity, and Claude Code providers. Use T3 Connect for normal access and SSH for administration
and recovery. See the [Orion T3 runbook](docs/t3-operations.md) for setup and
recovery.

The T3 service uses the exact Nix Codex executable and a separate
`~/.local/state/codex/t3-orion` home. It references the existing mutable Codex
authentication out of store, exposes Codex, Antigravity, and Claude Code while
disabling provider updates, and runs with `$HOME` as its default working
directory.

Use an external SSH session for maintenance that can restart T3 (or run
`host-setup t3-pair` / `host-setup-t3-pair` when creating a temporary local
port-forwarded pairing token). Select
**Supervised** before the first message of a fresh thread when approval
boundaries matter. The service-specific Codex defaults do not
override a thread's explicit Full-access request. Repository checkpoint and
revert ownership follows [ADR 0009](docs/adr/0009-separate-t3-conversation-runtime-from-repository-work.md).
Use the repository's Jujutsu commands for history changes in colocated
working copies.

#### Workstation desktop clients for Orion

Torvalds, Turing, and Neumann install the same pinned T3 desktop output.
Use the app as a client when doing work on Orion.

1. Open **T3 Code (Beta)** from the desktop launcher, or run
   `t3code-desktop` in a terminal. Nix owns app updates; use the pinned package
   rather than the app's updater or a separate installer.
2. Workstations run a persistent loopback `t3code.service` (`127.0.0.1:3773`)
   whose `t3-workstation-prepare-runtime` pre-start step automatically writes
   `localEnvironmentEnabled: false`, `serverExposureMode: "local-only"`, and
   `tailscaleServeEnabled: false` to `~/.t3/userdata/desktop-settings.json` and
   enables the pinned `codex`, `antigravity`, and `claudeAgent` providers in
   `~/.t3/userdata/settings.json`. Leave **Local environment** off when using
   the desktop app with Orion so it does not compete with `t3code.service` on
   `~/.t3`.
3. Sign in to the same **T3 Connect** account already linked to Orion and
   choose **Orion** (or another linked host) in Environments. To expose the
   workstation's own `t3code.service` in T3 Connect, run `host-setup t3-connect`
   (which uses `T3CODE_CLOUDFLARED_PATH`); for Tailscale HTTPS peer links, use
   `host-setup t3-link` ([docs/t3-operations.md](docs/t3-operations.md)).
   Opening an existing Orion project/thread keeps providers, Codex
   authentication, workspaces, and active agents on Orion; no Orion credential
   files need to be copied to the workstation, and T3 Connect sign-in is
   separate from provider authentication.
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

The web client also supports environments advertising `serverBrowser`.
Select the Orion environment, then verify that the server tab is visible and
that its remote controls reach the page before signing in.

#### Browser and HTML previews

The cached `llm-agents` T3 package patches `PreviewBrowser.ts` on Linux to run
Nixpkgs' `playwright-driver.components.chromium-headless-shell` directly from
the Nix store rather than downloading Chrome for Testing into `$T3CODE_HOME`.
`html_preview` and general headless profiles use that Nix-packaged headless
shell. Orion's native Electron uses T3's built-in persistent `default` profile.
Backend profile registration, native/headless selection, and native viewport
publication remain upstream. An unattached native tab can use a separate
headless context, so verify the actual runtime and account rather than treating the
profile name as authentication evidence.
`html_render` can publish an HTML answer even when the browser fails,
so successful publication alone does not verify rendering.

`hosts/orion/t3/t3-runtime.nix` retains a service-local `NIX_LD` and
`NIX_LD_LIBRARY_PATH` (using Orion's package set and host nix-ld loader) so any
other downloaded foreign ELF tools keep working without altering the cached T3
package or exposing a global `LD_LIBRARY_PATH` to Nix-packaged providers. A
private Fontconfig configuration supplies DejaVu, Noto CJK Sans and color
emoji. Orion uses the upstream desktop output without a local overlay, and
Electron and its backend inherit only T3's exact libsecret library path.
`T3CODE_SERVER_BROWSER_SANDBOX=1` retains
Chrome's sandbox under the nonroot service. Do not use `sudo t3 browser setup`,
patch downloaded binaries, or disable the sandbox to repair NixOS libraries.

When troubleshooting previews, check the runtime in `preview_status` and
open a disposable page. For HTML previews, include the text and emoji that
must render, then check the preview before publishing it.

#### Repository projects, implementation and review

1. Register the actual repository directory as a T3 Project, through the app
   or `t3_project_create` with its absolute `workspaceRoot`. Inspect
   `t3_project_list` first: `nixconf` is already registered at
   `/home/jungblee/nixconf`.
2. Keep implementation and independent review as separate assignments. Give an
   implementation task one outcome, an allowed file scope, and validation
   requirements. Give review a precise commit/diff and a read-only brief;
   address findings in the implementation thread. Codex alone can fill both
   roles. Discover models/options with `orchestrator_capabilities`; additional
   provider installations are not needed. Preserve selected model options in
   `delegate_task.target.options`, including inherited options when applicable.
3. Keep repository work on `jj` across every checkout so threads share one
   topic and history model. Read-only review and non-conflicting checks can run
   in the caller's checkout (`delegate_task` with `isolation: "shared"`,
   retaining its `taskId`, or `create_threads`), with each independent review
   round as a new delegation carrying prior findings and responses. When
   concurrent writers need a separate checkout, create a `jj` workspace
   (`jj workspace add <path> -r <base>`) — in colocated repositories this also
   creates the corresponding Git worktree (`jj 0.48+` default) — and attach a
   thread via `t3_thread_launch` with
   `workspaceStrategy: { type: "existing_worktree", worktreePath: "<path>" }`,
   removing it with `jj workspace remove <name>` when done. T3's own
   new-worktree options (`delegate_task` `isolation: "worktree"` or
   `workspaceStrategy.type: "worktree"`) create plain Git worktrees where `jj`
   does not run, and a shell `cd` or `git worktree add` does not bind a T3
   thread to a workspace, so those paths are not used here.
4. `jj workspace add` starts from the `-r <base>` revision you choose (or the
   closest immutable ancestor of `@` if `-r` is omitted) rather than carrying
   the parent workspace's working copy, so inspect `jj status` and pick the
   intended base first. Because all `jj` workspaces share one operation log,
   take back a single change with `jj abandon` or `jj rebase` so other threads'
   work stays intact; T3 checkpoint/revert and global `jj undo` or
   `jj op restore` can overwrite changes across sibling workspaces. Keep the
   repository's `jj` bookmark, sign-on-push, and forwarded-agent workflow intact
   for `main`: when publishing `main`, inspect
   `SSH_AUTH_SOCK=~/.ssh/auth_sock ssh-add -l` from Bash, restore the
   workstation's forwarded agent, and run `jj push-main` rather than weakening
   configured signing policy. An Orion agent pushing only a non-`main`
   integration bookmark over HTTPS without the forwarded agent passes a
   one-command `--config 'revsets.git-sign-on-push=none()'` override for that
   bookmark alone.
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

T3 Connect uses the pinned upstream build with public Connect identifiers
compiled into the client and server. Orion supplies cloudflared from Nix.
Accounts and environment links are managed in the app. Orion's controls are
**Settings → Sharing & access**. Clients choose **Settings → Environments**.

A public webhook URL requires the T3 Connect managed tunnel. Configure request
filters and replay keys in the task, and receive signing secrets through
`request_secret`, never through chat or Nix. A signed payload can still contain
untrusted text. No webhook, schedule, or external subscription is provisioned
by this Nix configuration.

For phone alerts, sign into the same T3 Connect account, enable **Publish
agent activity** under the environment's **Settings → Sharing & access**,
then enable **Device Notifications** and allow OS notifications in the
mobile app.

See the upstream
[project settings](https://github.com/pingdotgg/t3code/blob/main/docs/user/project-settings.md),
[remote access](https://github.com/pingdotgg/t3code/blob/main/docs/user/remote-access.md),
and [mobile notifications](https://github.com/pingdotgg/t3code/blob/main/docs/user/mobile-notifications.md)
for the app-owned controls.

### Tailscale and Orion exit node

All four NixOS hosts explicitly enable the Tailscale client. After the first
switch on each host, run `host-setup tailscale` (`host-setup-tailscale`, which
runs `sudo tailscale up --qr` idempotently with host flags) to enroll it once
into the same tailnet account already used by the phone:

```nu
host-setup tailscale
# Equivalent underlying command:
# sudo tailscale up --qr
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

Tailscale provides private networking independently of Orion's T3 Connect and
SSH access.

### Tailscale HTTPS (`*.tailscale.jungbl33.com`)

`profiles/tailscale-https.nix` imports `agenix` and configures Tailscale-only
HTTPS on each NixOS host (`<host>.tailscale.jungbl33.com` and wildcard
`*.<host>.tailscale.jungbl33.com`):

- `security.acme` obtains a Let's Encrypt certificate covering both
  `<host>.tailscale.jungbl33.com` and `*.<host>.tailscale.jungbl33.com` via
  Cloudflare DNS-01 (`1.1.1.1:53`, backed by wildcard `*.<host>.tailscale.jungbl33.com`
  `A` records) using an `agenix`-encrypted credential (`dnsSecretEnrollment` ->
  `/run/agenix/tailscale-cloudflare-dns`). Unenrolled hosts without an explicit
  override gate `acme-order-renew-<host>.tailscale.jungbl33.com.service` with
  `ConditionPathExists` so switches and boots succeed cleanly before enrollment.
- Workstations (`neumann`, `torvalds`, `turing`) use a native `age` host identity
  at `/etc/age/host.key` (`age.identityPaths`) so `sshd` stays off on desktops
  and laptops; `orion` uses its SSH host key.
- `services.caddy` terminates TLS on TCP `443` with `auto_https disable_redirects`,
  serves a `200` readiness response on `<host>.tailscale.jungbl33.com`, and
  `profiles/t3-setup.nix` adds `t3.<host>.tailscale.jungbl33.com` reverse-proxying
  to `http://127.0.0.1:<localPort>` (`39773` on `orion`, `3773` on workstations).
- The firewall opens TCP `443` only on `tailscale0`, keeping ports `80` and
  `443` closed on public and LAN interfaces.

On each workstation (`neumann`, `torvalds`, `turing`), run `host-setup age-key`
(`host-setup-age-key`, with `--status` or `--public-key`) once to generate
`/etc/age/host.key` idempotently and print its `age1...` public key without
installing `.env` files manually:

```nu
host-setup age-key
# Equivalent underlying steps (`age-keygen` is installed on PATH by profiles/tailscale-https.nix):
# sudo install -d -m 0700 -o root -g root /etc/age
# if (sudo test -s /etc/age/host.key | complete).exit_code != 0 {
#   sudo age-keygen -pq=false -o /etc/age/host.key
#   sudo chmod 0400 /etc/age/host.key
# }
# sudo age-keygen -y /etc/age/host.key
```

Then enroll `hosts/<host>/tailscale-cloudflare-dns.age` with rules in
`hosts/<host>/tailscale-agenix-rules.nix` (naming the host's `age1...` key and
the independent administrator recovery key), pass `dnsSecretEnrollment` to
`profiles/tailscale-https.nix` in `hosts/<host>/default.nix`, and run `nh os switch`.

To expose another local service behind `<host>.tailscale.jungbl33.com`, override
`services.caddy.virtualHosts."<host>.tailscale.jungbl33.com".extraConfig` in that
host or feature module (for example `reverse_proxy http://127.0.0.1:<port>`). To
split additional services by subdomain, add virtual hosts for
`<service>.<host>.tailscale.jungbl33.com` reusing
`useACMEHost = "<host>.tailscale.jungbl33.com"` (for example,
`profiles/t3-setup.nix` exposes `t3.<host>.tailscale.jungbl33.com` across all
four hosts).

For Windows host `ritchie` (`ritchie.tailscale.jungbl33.com`), build or download
Caddy with the `caddy-dns/cloudflare` plugin, supply
`CLOUDFLARE_DNS_API_TOKEN` from `~/.config/cloudflare/acme/ritchie.env`, use a
`Caddyfile` with `auto_https disable_redirects` and
`tls { dns cloudflare {env.CLOUDFLARE_DNS_API_TOKEN} }`, and restrict Windows
Defender Firewall inbound TCP `443` to the `Tailscale` interface.

### Ritchie Remote Desktop

Neumann, Torvalds, and Turing install the declarative `ritchie-rdp` launcher
and its matching `sdl-freerdp` binary (`home/desktop/remote-access.nix`).
Search for **Ritchie Remote Desktop** in Noctalia or run this command in a
graphical Niri session:

```nu
ritchie-rdp
```

The launcher runs the SDL3 native Wayland `sdl-freerdp` client
(`SDL_VIDEO_DRIVER=wayland`) from a locally overridden FreeRDP 3 build with
`openh264 = null` (so FreeRDP selects FFmpeg `libavcodec` instead of OpenH264
for Windows GPU-encoded H.264/AVC444 streams) and `WITH_RDPEUDP=ON` (enabling
UDP multitransport). It connects through the Tailscale MagicDNS name `ritchie`
as the local Windows account `RITCHIE\User` with `/sec:nla`, `/cert:tofu`,
`/gfx:avc444`, `/multitransport:udp`, `/network:auto`, `+dynamic-resolution`,
`+auto-reconnect` (`/auto-reconnect-max-retries:10`), text-only clipboard
(`/clipboard:direction-to:all,files-to:off`), and `/sound:sys:pulse`. No fixed
tailnet IP, password, PIN, certificate bypass, file clipboard, or device
redirection (drive, microphone, USB, printer, smart-card) is enabled.

Enter the account's actual Windows password in the SDL credential dialog; a
Windows Hello PIN will not work for RDP. FreeRDP stores accepted TOFU server
certificates under `~/.config/freerdp/server`. Confirm the first fingerprint
and investigate any unexpected later certificate change rather than bypassing
verification. For one-off overrides (such as `/gfx:avc420` or
`/multitransport:tcp-only`), invoke the installed `sdl-freerdp` binary directly.

Ritchie remains Windows-owned mutable state: Remote Desktop and NLA must stay
enabled, Tailscale must run unattended, and the PC must remain powered and
awake. Full-screen 60 FPS GPU H.264 encoding additionally relies on Windows
Terminal Services policies (`bEnumerateHWBeforeSW=1`,
`AVCHardwareEncodePreferred=1`, `AVC444ModePreferred=1`, and
`DWMFRAMEINTERVAL=15`). Its Windows Firewall should permit RDP only from the
intended tailnet peers. Tailnet policy should separately grant only the owner
identity access to Ritchie TCP and UDP 3389. Do not expose 3389 through a
router port-forward or Tailscale Funnel.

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

### JMAP mail on workstations (Vega Stalwart)

[The mail module](home/apps/mail.nix) configures Neumann, Torvalds, and Turing
for `me@jungbl33.com` at `https://mx.jungbl33.com/jmap/session` (HTTP Basic with
Stalwart app passwords). It registers
the pinned [JMAP Mail Notifier](https://github.com/jungbl33/noctalia-jmap-mail-notifier)
flake source as a read-only Noctalia `path` plugin source (`jmap-mail`, after the
built-in `official` and `community` git sources in
[home/desktop/noctalia.nix](home/desktop/noctalia.nix)) and enables
`jungbl33/jmap-mail-notifier`. Add its **inbox** widget in Noctalia
under **Settings → Bar** on each workstation. Keep credentials out of Noctalia's
settings, which override the managed configuration.

- Click the widget or a summary notification to toggle the unread Inbox panel.
  **Open mail** focuses or launches aerc. Clicking a message row or an individual
  notification passes its JMAP ID to the packaged
  [aerc-open-mail](home/apps/aerc-open-mail.py) as `-- {id}`. The plugin hides
  **Mark as read** when the server reports read-only access or rejects the write.
- The opener uses aerc's Unix socket and the global
  [`:view-uid` command](home/apps/aerc-view-uid.patch) to open the Inbox message
  even when a different folder is selected. Concurrent clicks share one Ghostty
  launch. Closing its window [terminates aerc on SIGHUP](home/apps/aerc-no-sighup-reload.patch).
  Use `:reload` inside aerc to reload configuration.
- aerc previews HTML with `w3m` and [renders supported images](home/apps/aerc-inline-octet-stream-images.patch)
  through Vaxis, including GIF and image attachments mislabeled as
  `application/octet-stream`. Use `:open` for an external viewer.

#### Provisioning and rotation

[agenix](roles/jungblee-workstation/jmap-mail-secrets.nix) uses the enrolled
workstation's `/etc/age/host.key` to install two files owned by `jungblee` with
mode `0400`. Noctalia reads `/run/agenix/jmap-mail-notify`, and aerc reads
`/run/agenix/jmap-mail` through `source-cred-cmd`. Create two Stalwart app
passwords at `https://mail.jungbl33.com/settings/security` (**App Passwords**).

1. Run `host-setup age-key` on each new workstation. Add its public key to
   [jmap-mail-enrollment.nix](roles/jungblee-workstation/jmap-mail-enrollment.nix).
   Keep an independent recovery recipient. [Both agenix rules](roles/jungblee-workstation/jmap-mail-agenix-rules.nix)
   use all enrolled host and recovery keys.
2. Point `NH_FLAKE` at the checkout. Run the appropriate
   [setup command](roles/jungblee-workstation/host-setup-jmap-mail.sh) as your
   regular user. Enter app passwords only at the prompts.
   - For initial setup, run `host-setup jmap-mail`. It prompts for the
     notification app password first, then the aerc mail app password.
   - After changing recipients, run `host-setup jmap-mail --rekey` on an enrolled
     host that can decrypt the existing pair, or use
     `host-setup jmap-mail --rekey -i /path/to/recovery.agekey`. Rekeying preserves
     the credential values.
   - To replace credentials, run `host-setup jmap-mail --force`. Add `--notify-only`
     or `--mail-only` to replace just one when the other ciphertext exists.
3. Include both encrypted `.age` files in the checkout used by each workstation,
   then run `nh os switch <flake-dir>` there. Neither file is needed for bootstrap. A lone
   ciphertext, directory, or symlink fails the NixOS assertion. Hosts outside
   the enrollment list receive neither secret.
4. Run `host-setup jmap-mail --status` to check enrollment, the two ciphertext
   paths, and the presence of readable, nonempty runtime files. This check
   does not authenticate to Stalwart or compare the decrypted credentials.

### Other workstation applications

Neumann, Torvalds, and Turing install Zen Browser through
`roles/jungblee-workstation/browser-vault.nix`, which re-wraps
`zenPackage.unwrapped` with its `firefoxVersion` (for nixpkgs' FFmpeg ABI
check), injects `defaultPref` AutoConfig prefs for `discord.com`
`+WindowOuterSize` (preventing Discord's DevTools logout heuristic with Zen's
vertical sidebar) plus Linux low-memory tab unloading (`unloadOnLowMemory`,
1280 MiB `MemAvailable` threshold, 5-minute idle minimum) and bounded content
process counts (`dom.ipc.processCount.webIsolated = 1`,
`dom.ipc.processCount = 4`), keeps `policies.json` empty (avoiding Firefox's
"managed by your organization" banner), and pairs the same `mainProgram` across
`1password/custom_allowed_browsers`, `xdg.mimeApps`, and Niri's `Mod+B` /
`Mod+Shift+B` binds. `Mod+Shift+B` invokes Zen with an external URL so Niri can
trigger Little Zen on Wayland; enable Zen's in-app setting to open external
links in Little Zen for that shortcut to float as a Little Zen window.

Neumann, Torvalds, and Turing install Obsidian (with `obsidian-settings-sync.service`)
and Zed as their graphical development editor. Their commands are `obsidian`,
`obsidian-cli`, and `zeditor`. All hosts enable `nix-ld` as the compatibility
fallback for ordinary Linux binaries downloaded by trusted editor extensions.
Each host selects that ABI policy explicitly; nix-ld neither trusts nor
sandboxes a binary, and Nix packages remain the preferred source for stable
language tooling. The bounded exception and its removal triggers are recorded
in [ADR 0002](docs/adr/0002-enable-host-wide-nix-ld-compatibility.md).

Neumann, Torvalds, and Turing use the locked `nix-index-database` NixOS module for
`nix-locate`, Nushell command-not-found suggestions, and comma. Orion intentionally
leaves that workstation profile disabled. The database advances only when its flake input is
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

The shared `a` alias and tmux bindings are general interactive tools across
Orion and the three workstations. `a` creates or reattaches the `main` session.
Detach with `Ctrl-a d`; use `Ctrl-a c` for a window, `Ctrl-a |` / `Ctrl-a -`
for panes, `Ctrl-a h/j/k/l` to move, `Ctrl-a H/J/K/L` to resize, `Ctrl-a z` to
zoom, and `Ctrl-a [` for vi-style copy mode.

## Vega storage, cache, backup, and mail

`hosts/vega/` configures a headless KVM VPS (60 GB OS volume `/dev/vda` labeled
`vega-root` + 2 TB data volume `/dev/vdb` labeled `vega-data` mounted at `/srv`
with `nofail`) with static `systemd-networkd` IPv4/IPv6, key-only SSH
(`profiles/sshd-policy.nix`), Tailscale client, and no Hjem or
`profiles/nix-ld.nix`:

- **Bootstrap disk layout** (`hosts/vega/bootstrap-disk.nix`): kexec-only
  `parted`/`mkfs.ext4` script that formats `/dev/vda` (GPT + 1 MiB `bios_grub`
  + ext4 root) and initializes `/dev/vdb` only when blank (`blkid` guard) so OS
  reinstalls preserve `/srv`.
- **Attic binary cache and morning builds** (`hosts/vega/attic.nix`,
  `morning-build.nix`): Tailscale-only Attic cache (`http://vega:8080/nixconf`)
  populated daily at 05:00 Asia/Seoul by offloading all five host closures to
  `grimoire` (setup via `sudo host-setup attic` and `sudo host-setup morning-builder`),
  and syncing `grimoire`'s standalone Hjem profile when active state differs.
  Bootstrap `grimoire` once before relying on daily sync by realizing both
  pinned outputs (`grimoire-hjem` and `hjem`) under `accept-flake-config = false`,
  running `hjem standalone switch --store-path "$cfg"`, verifying a fresh SSH
  login (`nu`, `hx`, `jj`, `git`, `TERMINFO_DIRS`), and retiring the old
  Home Manager profile (`home-manager-path`, `~/.config/direnv/lib/hm-nix-direnv.sh`,
  and any `.backup-*` files after review). If a switch fails mid-flight, recover
  explicitly with `hjem standalone rollback --generation <known-good-id>`;
  Vega's sync is commit-gated (`last-grimoire-home-commit`), so a manual
  rollback stays pinned until a new commit lands or `--force` is passed.
- **Append-only backups** (`hosts/vega/restic-server.nix`, `hosts/orion/backup.nix`):
  Tailscale-only Restic REST server storing Orion's daily 03:30 SQLite-safe
  snapshots on `/srv` with optional Cloudflare R2 off-site copy (setup via
  `sudo host-setup restic-server`; see [docs/backup-restore.md](docs/backup-restore.md)).
- **Self-hosted mail** (`hosts/vega/mail.nix`): Stalwart 1.x (RocksDB metadata
  on NVMe `/var/lib/stalwart/db`, FileSystem blobs on `/srv/stalwart/blobs`,
  SMTP2GO outbound relay, Caddy HTTPS/ACME on `mx.jungbl33.com`) + Bulwark
  1.26.1 webmail (`mail.jungbl33.com`), with daily local Restic snapshots and
  Cloudflare R2 off-site copy (setup via `sudo host-setup mail`).

## Laptop power and fingerprint

Torvalds and Turing currently select the same TuneD/TLP/logind values in their
own host-local power modules. The values may diverge when hardware-specific
power evidence requires it; that is why the modules are not in the shared
profile directory.

Turing also carries two host-local workarounds for the GX701GX's faulty
built-in media keys: `hosts/turing/input.nix` merges `mute`/`volumeup`/
`volumedown = "noop"` into `keyd`'s `default` keyboard profile (which also
suppresses those keys on attached external keyboards until the built-in
keyboard is repaired), and `hosts/turing/power.nix` runs
`turing-disable-xhc-wake` before `sleep.target` to disable `XHC` in
`/proc/acpi/wakeup` so spurious media-key signals do not wake deep sleep
(recover from suspend with the physical power button).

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
first rebuild, update the reader firmware if needed, then run
`host-setup fingerprint` (`host-setup-fingerprint`) to enroll and verify one
finger as mutable machine state:

```nu
lsusb | find 06cb:00bd
fwupdmgr get-devices
sudo fwupdmgr refresh
sudo fwupdmgr get-updates
sudo fwupdmgr update
host-setup fingerprint
host-setup fingerprint --verify
# Equivalent underlying commands:
# fprintd-enroll -f right-index-finger jungblee
# fprintd-list jungblee
# fprintd-verify -f right-index-finger jungblee
```

Firmware changes may require a complete shutdown and power-on. Nix enables the
service and constrains its consumers; it never attempts to flash firmware or
enroll biometric data during activation.

## Dynamic theme ownership

Nix owns one shared Starship prompt policy. Orion and `grimoire` render it
as a static configuration in Hjem. Neumann, Torvalds, and Turing give the same policy to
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

- Btop, Ghostty, GTK 3/4, Helix, Luciole, Niri, and Qt use explicit templates from the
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

Qt is an explicit Hjem/NixOS endpoint (`home/desktop/toolkits.nix`) rather than a Stylix target. Qt 5
and Qt 6 use qtct with the built-in Fusion style, enable their Noctalia custom
palette, and retain the declared WhiteSur icons and Sarasa fonts. Standard file
dialogs go through XDG Desktop Portal and Niri routes FileChooser to Luciole
with GTK fallback (`luciole;gtk`). There is no Kvantum package or theme, and use of GTK/GNOME portal
backends does not install or delegate appearance to a full GNOME desktop.

The evaluation-time `desktop-theme-contract` checks packages, GTK
version/runtime-owner policy, `qt.style.package == null`, `qt5ct`/`qt6ct`
Appearance (`style == "Fusion"`, custom palette, WhiteSur icons,
`xdgdesktopportal`) and Sarasa font settings, Qt session variables
(`QT_QPA_PLATFORMTHEME`, `QT_STYLE_OVERRIDE`), and FileChooser portal
routing (`luciole;gtk`) on Neumann, Torvalds, and Turing; `luciole-contract`
checks Luciole's portal registration, Apps menu launch entry, directory MIME default,
floating chooser rule, validated `config.toml`, and Noctalia palette template;
`theme-projection-contract` checks
`nix_gtk_apply` synchronous `/gtk/apply.sh` hook wiring, validated Noctalia
config, Noctalia foreground startup, and community template projection. Doctor
checks live Noctalia theme mode and GTK `noctalia.css` palette presence without
failing on allowed UI overrides. These checks do not prove every application's
visual result or hot reload; representative GTK 3, libadwaita, Qt 5, and Qt 6
applications still need a light/dark runtime check after activation. The
ownership and evidence boundary is recorded in
[ADR 0016](docs/adr/0016-separate-toolkit-structure-from-noctalia-palette.md).

Nix owns that default selected-ID inventory and the stable consumer selections;
Noctalia's UI overlay may choose a different effective inventory. Hjem
keeps the Bat, Fastfetch, and Lazygit settings roots absent and mutable instead
of placing store-backed files where their reviewed community hooks must merge
colors. The independent theme worker creates the mutable Bat root and its
Ghostty syntax mapping, and creates a strict `{}` Fastfetch root only when it is
missing. It preserves an existing path; the workstation closure also supplies
the hook's declared `jq` prerequisite. Community hooks are likewise
delegated the bounded root mutations needed to enable the generated theme in
Obsidian vaults, Yazi, and discovered Zen profiles. These roots are
runtime-owned rather than competing Hjem files.
Vesktop and Zed watch their generated leaves and are the consumers for which the
topology claims live color refresh. The Doctor's representative structure checks
only show that a plausible generated leaf is present; the live claim additionally
requires a running instance to observe a palette
change. Bat, Fastfetch, Lazygit, Obsidian, Yazi, and Zen have next-process or
next-load semantics; an already-running consumer may still need its own reload
or restart.

Community metadata and template files arrive asynchronously in Noctalia.
Noctalia now tracks `communityCacheStates` in its template deduplication check,
while the independent `apply-noctalia-community-themes` worker still initializes
missing Bat/Fastfetch roots and waits up to 90 seconds on a cold cache for
selected `$XDG_STATE_HOME/noctalia/community-templates/<id>/template.toml`
manifests to appear, calling `noctalia msg templates-apply` as new IDs become
ready (exiting immediately on a warm cache) until clean-profile workstation
verification confirms the cold-cache watcher can be retired. Normal palette changes use
Noctalia's hot-reload path afterwards, with `nix_gtk_apply` (`hook_async = false`)
synchronizing `adw-gtk3`/`adw-gtk3-dark` for the exact rendered generation mode
while Noctalia's built-in `sync_color_scheme` owns `color-scheme`. If the catalog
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
window steady when a launcher takes keyboard focus. Firefox/Zen PiP opens
floating, compact (25% × 25%), unfocused in the bottom-right corner, and stays
fully opaque even while another window is active.

Ghostty uses an opaque client background and the ordinary Niri window opacity
above, including its text. On Torvalds, Ghostty renders the Dawn background
white at 70% background opacity; opening the same configuration with
`ghostty --gtk-single-instance=false --quit-after-last-window-closed=true --background-opacity=1`
restores its cream color. This workaround retains Noctalia's dynamic palette and
avoids the affected client alpha path. A [similar upstream report](https://github.com/ghostty-org/ghostty/discussions/10296)
describes bright translucent backgrounds becoming white. Recheck background-only
transparency after a Ghostty update before restoring it; the current workaround
does not keep text fully opaque.

Zed selects the community-provided standard `Noctalia Dark` and `Noctalia Light`
variants. These retain different editor, sidebar, toolbar and tab backgrounds;
the Transparent variants erase several of those surfaces and flatten the UI.
Zed follows the ordinary Niri window opacity above, including its text.
A one-pixel active pane border uses the
theme's selected-border color to mark the editing area. Noctalia owns the
palette and theme updates. Configuration checks do not
prove the final contrast or rendered appearance on a particular wallpaper.

Zen's current community stylesheet explicitly paints opaque browser backgrounds.
It therefore uses the ordinary Niri window opacity without profile edits or CSS
overrides to make websites transparent. Blur is visible
through translucent areas, while opaque content covers it.
Compositor-defined blur follows surface geometry, so client-drawn margins or
irregular shapes can show a blurred rectangle. After activation, verify windows,
panels, and popups in the actual Niri session, including a launcher, an unfocused
PiP, Ghostty with Helix/Yazi, and Zed in both light and dark modes. Configuration
validation alone does not prove the rendered effect or GPU cost.

Niri starts `apply-noctalia-community-themes` independently and in parallel.
This best-effort worker owns its small mutable root initialization (Bat and
Fastfetch) plus the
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
`drop`.

There is no launch-time enforcement boundary for GUI settings. The separate
90-second first-fetch worker remains a temporary compatibility mechanism and can
be reduced or removed under the trigger recorded in
[ADR 0005](docs/adr/0005-use-reviewed-noctalia-community-theme-inventory.md).
The liveness and override decision is recorded in
[ADR 0017](docs/adr/0017-separate-noctalia-liveness-from-theme-maintenance.md).

## Editor and development tooling

The shared user capsule provides Helix, `nixd`, `nixfmt`, `ty`, and Ruff on
every host. These are host-local runtime tools: local editors use the Neumann,
Torvalds, or Turing copies, while a Zed Remote project uses the Orion copies.
The same capsule writes only Zed's cross-host language baseline and defaults its
package to `null`; the workstation role's development module adds the graphical
client, fonts, local UI behavior, and a direct PATH wrapper for those same
tools. The wrapper keeps local language servers independent of shell-environment
capture, while Orion's remote server uses its shared user PATH. This split
follows Zed's real client/server settings boundary rather than dividing settings
by file type.

Python editing splits responsibilities cleanly between two Rust-native language
servers: `ty` owns type safety (`diagnosticMode = "workspace"`, with
`possibly-missing-*`, `possibly-unresolved-reference`, `unused-awaitable`, and
ignore-comment errors promoted to `"error"`), completions, and Python
docstring/region folding; Ruff owns annotation presence (`ANN`), Google-style
docstrings (`D`), lint/security/complexity rules, formatting, and import
organization (`source.organizeImports.ruff`). A Python repository must still put
its actual checking and lint rules in `pyproject.toml` (`[tool.ty]` and
`[tool.ruff]`), so CLI runs, Helix, and Zed share one project contract instead
of editor-specific copies.

The graphical workstation role declaratively installs the `nix` and
`custom-code-folding-lsp` Zed extensions, and `home/apps/zed/base-settings.nix` enables
`document_folding_ranges = "on"` globally with `# region` / `# endregion`
matching so region folding works across Python, Nix, and other languages. Zed
automatically forwards installed extensions to Orion for remote sessions.

`zed-settings-sync.service` merges the declared Zed baseline into its mutable settings file on
activation and config changes (and `hjem/grimoire.nix` links the same read-only baseline on `grimoire`). Nix is the semantic authority for declared keys and reasserts them
then; Zed owns undeclared keys and direct experiments between activations. A key
removed from Nix is not deleted from the mutable file automatically; retire such
a key once in Zed's settings UI. This key-and-time ownership contract is
recorded in [ADR 0003](docs/adr/0003-split-zed-settings-authority-by-key-and-time.md).

This repository tracks `.zed/settings.json` and `.helix/languages.toml` for
nixconf-specific option graphs. Their expressions evaluate the current
worktree instead of a hard-coded `~/nixconf`, and use the broader Torvalds
NixOS and integrated Hjem graphs as the default editing lens. Zed
applies project settings only after the worktree is trusted. Try local editor
changes in the current Jujutsu change; promote a value into Hjem only
after it proves to be a stable cross-project default. `nix flake check` remains
the whole-repository contract for all five hosts.

Helix keeps its stable editing behavior in the shared capsule. The graphical
workstations select the Wayland clipboard provider; Orion uses an OSC 52 provider so Space-y and
Space-p cross the SSH terminal boundary. Ghostty prompts before allowing a
remote clipboard read.

The formatter processes one Nix file at a time. Use `nix fmt -- flake.nix` for
an individual file; the formatting check in `nix flake check` walks the whole
repository safely.

All hosts integrate direnv with Nushell and nix-direnv for project repositories
that ship an `.envrc` (explicit `direnv allow` required after a clone or
`.envrc` change). The weekly `nh clean` uses `--no-direnv` to preserve project
GC roots between visits; retired checkouts release their cached paths once
their `.direnv` directory is removed.

`nixconf` itself intentionally does not check in an `.envrc`. `nix-direnv`'s
`use flake` runs `nix flake archive` on cache refresh, which downloads every
input in this multi-host `flake.lock` even though `devShells.default` only
provides `nixd`, `nixfmt`, and `nushell` (all already installed in every host's
shared user environment). Run `nix develop` explicitly when you want the
flake's unstable dev shell.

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
work never updates inputs implicitly. Each commit on `main` must leave a
usable configuration. Before merging, combine temporary trial steps into the
finished change and use the commit message to explain its lasting purpose.
Keep documentation focused on current behavior and the reasons and procedures
needed to use, maintain, or recover it. Record rollout and verification results
in the change history.

```nu
nix fmt -- path/to/file.nix
nh os build   # build without activation
nh os test    # activate without changing the boot default
nh os switch  # persist an accepted configuration
```

Use the [input review procedure](docs/input-updates.md) to evaluate a separate
candidate lock before adopting an update.

Use only the stage needed. Update inputs in a separate change so cache misses
and failures keep one cause:

```nu
jj new -m "Update noctalia"
nix flake update noctalia
nh os build
nh os test
```

Run `nh os switch` only after accepting the update. Do not add a permanent
`experimental.nix` or a second Hjem activation path: experiment in the
canonical file, then abandon or refine the JJ change.

## Boundary rules

- Repeat selection facts in host manifests; hide their implementation and
  invariants in the narrowest concrete capability.
- Apply DRY to values that must change together, not to things that merely look
  identical today. Unify shared internal protocols inside one subsystem
  (`profiles/t3-setup.nix`, `home/desktop/theme/default.nix`),
  but keep independent host manifests, hardware policies, and lifecycles
  separate even when their current values match.
- Weigh the cost of removing friction before refactoring. Keep small explicit
  duplication when removing it would only reverse a coupling direction, hide
  priority overrides (`lib.mkForce`), force folder symmetry on tiny files, or
  rebuild multi-hop argument-forwarding chains.
- Prefer valid-by-construction composition over defensive assertions. Assertions
  are reserved for relationships between independently owned values, especially
  security and recovery boundaries.
- Personal applications and behavior belong to Hjem. System services,
  hardware support, global trust, and recovery tools belong to NixOS. When a
  capability spans OS policy and Niri session bindings or environment (browser
  allowlist, 1Password agent, input method), pair both halves in one vertical
  role module.
- Nix may own a generated policy or template while a runtime theme provider owns
  its mutable projection. For a shared mutable file such as Zed settings,
  ownership is instead disjoint by semantic key and effective time: Nix
  reasserts declared keys at activation and the application owns the rest.
- Keep `system.stateVersion` with the deployment that owns
  its migration history. Do not update it as part of a channel upgrade.
- Do not add a reusable option interface until a second real consumer exposes a
  stable degree of freedom. An established public contract, a security or
  ownership boundary, or costly irreversibility may justify an earlier boundary
  when its prevented failure and review trigger are recorded.
- Declare proven invariants while preserving a direct mutable surface for cheap
  experiments; promote repeated choices into the narrowest stable owner. Retire
  dormant experiments, one-time migration shims, and superseded checks instead
  of leaving commented-out imports in place, and record the retirement in the
  owning ADR.
- Treat evaluated Nix and runtime observation as current facts, the
  [handbook](docs/README.md) as method, and [ADRs](docs/adr/README.md) as accepted
  project decisions. Repair drift instead of letting one surface silently
  impersonate another.

## Validate

```nu
nix flake check --keep-going
nu scripts/doctor.nu                 # infer the current host
nu scripts/doctor.nu --host neumann # select the desktop workstation
nu scripts/doctor.nu --host orion   # select Orion; reject a known-host mismatch
nu scripts/doctor.nu --host turing  # select the GX701GX workstation
```

`nix flake check` builds all five hosts, checks formatting and doctor syntax,
compares the Zed and Helix nixd project expressions, verifies the derived Orion
access contract, and exercises invalid compositions against their owning
assertions.

The doctor entrypoint (`scripts/doctor.nu`) delegates to domain modules under
`scripts/doctor/{common,t3,workstation,orion}.nu`. It accepts `auto`,
`neumann`, `orion`, `torvalds`, or `turing` (the four Hjem NixOS hosts; Vega
verifies via `sudo host-setup status`) and is read-only. `auto` uses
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
1Password, SSH, suspend, fingerprint, and Noctalia effective-state and theme
observations, and workstation `t3code.service` (port 3773), desktop settings,
T3 providers, and T3 Connect status.
Turing adds the same workstation checks but skips fingerprint enrollment
because GX701GX has no declared fingerprint capability. Neumann applies the
same graphical checks and skips fingerprint and laptop power checks. Orion adds the
forwarded agent, user-manager linger, and T3 checks: it distinguishes the native T3
owner from its waiting runner, checks private runtime roots, T3 providers, and T3
Connect tunnel status, and ensures no Tailscale Serve target forwards to loopback
port 39773 and Tailscale Funnel remains disabled. It also checks Orion's Rex
login server and Tailscale Serve units. Missing external Tailscale
enrollment remains `UNPROVEN`; runtime drift after those prerequisites is a failure.
These are boundary observations, not proof of
complete end-to-end health. The canonical checkout path is `~/nixconf`, matching
`NH_FLAKE` on Orion and the three workstations.

The doctor never applies templates, enrolls a fingerprint or Tailscale node,
changes Serve/Funnel state, performs HTTPS consent, starts a
service, or restarts a process. After inspecting a failure or unproven
prerequisite, run `host-setup status` / `host-setup` (or the feature-specific `host-setup-<name>`
command documented in the relevant section above) and follow
[docs/onboarding.md](docs/onboarding.md) for non-CLI steps, then rerun the
doctor in a fresh real host session. Runtime validation must still be performed
after activation; this document does not claim that those checks have already
passed.
