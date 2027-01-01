# Migrate Torvalds from ext4 to Btrfs (Ephemeral `@root` + Durable `@home`)

**Do not merge, deploy, or switch this topic on the ext4 installation.**
Disko erases the whole KIOXIA SSD, including its ESP. The new system, swap,
`@home`, and `@persist` are unencrypted; anyone with physical access can read
them. Use AC power, a local console, and an independent off-disk backup volume.
Keep the backup until at least two successful cold boots.

## Layout (Option 1A)

| Partition / Subvolume | Mountpoint | Lifecycle |
| --- | --- | --- |
| `disk-torvalds-ESP` (1 GiB vfat) | `/boot` | Persistent |
| `disk-torvalds-swap` (32 GiB swap) | swap (priority -1, behind zram 10) | Swap |
| `@root` (Btrfs `zstd,noatime`) | `/` (holds `/etc`, `/var` caches, `/tmp`, `/home/guest`) | **Deleted and recreated cleanly on every boot** |
| `@home` (Btrfs `zstd,noatime`, `neededForBoot`) | `/home/jungblee` | **Durable — survives every reboot whole** |
| `@nix` (Btrfs `zstd,noatime`, `neededForBoot`) | `/nix` | Durable |
| `@persist` (Btrfs `zstd,noatime`, `neededForBoot`) | `/persist` (system `/etc` & `/var` state only) | Durable |

No `@old_roots` archive is kept: `/home/jungblee` is never wiped, while
`/home/guest`, `/tmp`, and disposable root state are unlinked immediately in
initrd before `sysroot.mount`.

## Prerequisites

- **Time:** allow 1 to 1.5 hours excluding Steam games (`steamapps/common`), or
  about 20 to 30 minutes more to copy them. Everything before the point of no
  return can be abandoned by rebooting into the untouched ext4 system.
- **Tested NixOS Live USB (mandatory):** `torvalds` disables both
  `systemd-boot.editor` and `boot.initrd.systemd.emergencyAccess`, so if a fresh
  boot fails for any reason, a Live USB is the only recovery path. (kexec can
  run an installer without USB, but cannot rescue a broken first boot.)
- **External backup drive mounted at `/backup` (mandatory):**
  - Must use a **Linux filesystem** (`ext4`, `btrfs`, or `xfs` — optionally
    inside LUKS encryption). `exFAT`, `FAT32`, and `NTFS` **cannot** preserve
    Unix ownership, permissions, hardlinks, xattrs, and symlinks for
    `rsync -aHAXS`, and will fail before the wipe.
  - **Warning:** formatting a drive erases everything currently on it. Only use
    a drive already formatted with a Linux filesystem or one whose contents you
    have moved elsewhere.
  - **Required free space:** at least **130 GiB free** if excluding Steam
    (`steamapps/common`), or **250 GiB free** if copying Steam games too
    (covers the ext4 backup plus the ~15 GiB staged Nix closure and headroom).
- **Optional extra safety net (not a replacement for `/backup`):** you can also
  push non-credential personal folders (`~/Documents`, `~/Projects`, etc.) to
  Vega's append-only Restic server (`/srv/restic/torvalds`) before starting,
  and reuse the same repo for automatic AC-gated daily backups afterwards via
  `sudo host-setup-workstation-backup`.

## 1. Prepare on the running ext4 system

### 1.1 Test the NixOS Live USB once

Write a verified [NixOS x86_64 installer ISO](https://nixos.org/download/) to a
spare USB stick (≥ 4 GiB). Boot it once from the ThinkPad F12 menu with Secure
Boot disabled, verify keyboard, Wi-Fi (`nmtui`), and that the external `/backup`
drive is detected (`lsblk`), then boot back into ext4.

### 1.2 Close applications and mount `/backup`

Close all GUI apps (especially Zen, Ardia, Obsidian, 1Password, Steam, T3,
Aven, Beeper, Vesktop, Telegram) so SQLite databases and vaults flush cleanly.
Stop if `id -u jungblee` is not `1000`.

Mount your external Linux-filesystem backup drive at `/backup` and confirm both
filesystem type and free space:

```bash
lsblk -o NAME,MODEL,SIZE,FSTYPE,LABEL,MOUNTPOINTS
# If LUKS-encrypted: sudo cryptsetup open /dev/disk/by-id/<backup-part> backup-crypt
sudo mkdir -p /backup
sudo mount /dev/<backup-dev-or-mapper> /backup
findmnt -o TARGET,SOURCE,FSTYPE,OPTIONS -M /backup
df -h /backup
```

Expected output: `FSTYPE` is `ext4`, `btrfs`, or `xfs`, and `Avail` is ≥ 130G
(or ≥ 250G with Steam).

### 1.3 Export and stage the exact Btrfs system before wiping

Build `torvalds`'s `toplevel` and `destroyFormatMount` **before** wiping while
`http://vega:8080/nixconf` is reachable.

On **Orion**, export the reviewed commit without modifying any checkout:

```sh
rev=$(jj -R /home/jungblee/nixconf log --no-graph -r exp/btrfs-preservation -T commit_id)
echo "$rev"
out=$(mktemp -d)
git -C /home/jungblee/nixconf archive --format=tar "$rev" > "$out/torvalds-flake.tar"
(cd "$out" && sha256sum torvalds-flake.tar | tee torvalds-flake.tar.sha256)
echo "$out"
```

Copy `torvalds-flake.tar` and `torvalds-flake.tar.sha256` from Orion onto
`/backup/` (e.g. `scp orion:<out>/torvalds-flake.tar* /tmp/` then `sudo mv` to
`/backup/`).

On **Torvalds** (as `jungblee` in Bash), verify the archive, save the current
partition table onto `/backup/stage/`, build the Btrfs system and Disko script,
and verify every copied Nix store archive back from `/backup`:

```bash
set -euo pipefail
test "$(id -u)" = 1000
(cd /backup && sha256sum -c torvalds-flake.tar.sha256)
src=$(mktemp -d)
tar -xf /backup/torvalds-flake.tar -C "$src"
cd "$src"
host=path:$PWD#nixosConfigurations.torvalds
cfg=$host.config
stage=$(mktemp -d)
nix eval --raw "$cfg.disko.devices.disk.torvalds.device" > "$stage/disk"
nix build --no-link --print-out-paths "$cfg.system.build.toplevel" > "$stage/toplevel"
nix build --no-link --print-out-paths "$cfg.system.build.destroyFormatMount" > "$stage/disko"
nix eval --raw "$cfg.preservation.preserveAt.\"/persist\"" --apply 'p:
  builtins.concatStringsSep "" (
    map (d: "d ${d.directory}\n") p.directories
    ++ map (f: "f ${f.file}\n") p.files
  )' > "$stage/restore-paths"
cat "$stage"/{disk,toplevel,disko,restore-paths}
sudo install -d -m 0700 /backup/stage
sudo install -m 0600 "$stage"/* /backup/stage/
sudo sfdisk -d /dev/disk/by-id/nvme-KIOXIA-EXCERIA_PRO_SSD_148B4144KN26 \
  | sudo tee /backup/stage/torvalds-ext4.sfdisk >/dev/null
sudo chmod 0600 /backup/stage/torvalds-ext4.sfdisk
cache=file:///backup/nix-cache
sudo nix copy --to "$cache?compression=zstd" "$(< "$stage/toplevel")" "$(< "$stage/disko")"
sync
echo 3 | sudo tee /proc/sys/vm/drop_caches
sudo nix store verify --store "$cache" --recursive --no-trust \
  "$(< "$stage/toplevel")" "$(< "$stage/disko")"
```

Expected output: `torvalds-flake.tar: OK`, `disk` prints
`/dev/disk/by-id/nvme-KIOXIA-EXCERIA_PRO_SSD_148B4144KN26`, and `nix store verify`
exits `0` with no errors. Stop on any error. Cleanly unmount `/backup` and
reboot into the tested Live USB.

## 2. Boot the tested NixOS Live USB and mount `/backup`

Boot the tested Live USB from the ThinkPad F12 menu and open a root Bash shell
(`sudo -i`). Nothing below needs the Internet.

Unlock (if encrypted) and mount `/backup` outside `/mnt` on the **external
drive**, and run all remaining blocks in the **same root Bash shell**. Keep
`umask 022` throughout (under `077`, Disko and `nixos-install` create `0700`
subvolumes that break normal users).

```bash
set -euo pipefail
umask 022
lsblk -o NAME,MODEL,SERIAL,SIZE,FSTYPE,UUID,PARTLABEL,MOUNTPOINTS
# If LUKS-encrypted: cryptsetup open /dev/disk/by-id/<backup-part> backup-crypt
mkdir -p /backup
mount /dev/<backup-dev-or-mapper> /backup
findmnt -o TARGET,SOURCE,FSTYPE,OPTIONS -M /backup
df -h /backup
```

## 3. Make and verify the offline ext4 backup

```bash
export NIX_CONFIG="extra-experimental-features = nix-command flakes"
cache=file:///backup/nix-cache
B=/backup/torvalds-ext4
S=$B/root
H=$S/home/jungblee
P=/mnt/persist
findmnt -M /backup
disk=$(< /backup/stage/disk)
toplevel=$(< /backup/stage/toplevel)
disko=$(< /backup/stage/disko)
test "$disk" = /dev/disk/by-id/nvme-KIOXIA-EXCERIA_PRO_SSD_148B4144KN26
test -b "$disk"
test -s /backup/stage/torvalds-ext4.sfdisk
mountpoint -q /sys/firmware/efi/efivars
```

Confirm in `lsblk` that `236e9a2a-e633-43b4-be0e-027004e9d2e9` (ext4 root) and
`6749-3E23` (ESP) belong to the KIOXIA SSD serial `148B4144KN26`. Keeping
`steamapps/common` in `excludes` skips ~110 GiB of re-downloadable Steam game
binaries while keeping all saves (`Steam/userdata`); remove that line to copy
Steam games too (requires ≥ 250 GiB free on `/backup`).

```bash
excludes=(
  --exclude=/swap/swapfile
  --exclude=/home/jungblee/.local/share/Steam/steamapps/common
)
install -d -m 0700 "$B"
mkdir "$B/root" "$B/esp"
mkdir -p /old /old-esp
mount -o ro /dev/disk/by-uuid/236e9a2a-e633-43b4-be0e-027004e9d2e9 /old
mount -o ro /dev/disk/by-uuid/6749-3E23 /old-esp
test "$(awk -F: '$1=="jungblee"{print $3}' /old/etc/passwd)" = 1000
rsync -aHAXSx --numeric-ids "${excludes[@]}" /old/ "$S/"
rsync -rt /old-esp/ "$B/esp/"

# Drop Linux page cache so verification truly reads from the backup drive.
sync
echo 3 > /proc/sys/vm/drop_caches
rsync -aHAXxnic --numeric-ids "${excludes[@]}" /old/ "$S/" > /run/root.diff
rsync -rnic /old-esp/ "$B/esp/" > /run/esp.diff
cat /run/root.diff /run/esp.diff
test ! -s /run/root.diff
test ! -s /run/esp.diff
```

Expected output: `/run/root.diff` and `/run/esp.diff` are completely empty and
both `test ! -s` checks exit `0`.

### Preflight verification on the backup (still before wiping)

```bash
echo 3 > /proc/sys/vm/drop_caches
for path in "$H"/Projects/{jj-test,a-maze-ing} "$H/Documents/SecondBrain" "$H/VMs" \
  "$H/nixconf/.jj" "$H/orion-t3-recovery.agekey" "$H"/fastmail-migration.sqlite* \
  "$H"/nixconf-pre-normalization*; do
  test -e "$path"
  bytes=$(tar -cf - -C / "${path#/}" | wc -c)
  printf '%12s bytes  %s\n' "$bytes" "$path"
done
test -s "$H/orion-t3-recovery.agekey"
test -s "$H/fastmail-migration.sqlite"
test -s "$S/etc/age/host.key"
grep -Eq '^[0-9a-f]{32}$' "$S/etc/machine-id"
find "$S/etc/NetworkManager/system-connections" -type f | wc -l

# Extract only jungblee's password hash. Never print or commit it.
install -m 0600 /dev/null "$B/jungblee.hash"
awk -F: '$1=="jungblee" && $2 ~ /^\$/ {print $2; n++} END {exit n!=1}' \
  "$S/etc/shadow" > "$B/jungblee.hash"
test -s "$B/jungblee.hash"
sync
umount /old /old-esp
```

Expected output: every path prints a non-zero byte count, Wi-Fi profile count
matches your saved networks (~21), and `umount /old /old-esp` exits `0`.

## 4. Erase, restore, and install

**=== POINT OF NO RETURN ===**
Everything up to here only read the SSD; rebooting now returns straight to your
untouched ext4 system. Confirm no NVMe partition is mounted or active as swap,
`/mnt` has no mounts, and no other attached disk uses labels
`disk-torvalds-{ESP,swap,root}`. Disko's confirmation prompt must list **only**
`/dev/disk/by-id/nvme-KIOXIA-EXCERIA_PRO_SSD_148B4144KN26`. Abort on any mismatch.

```bash
lsblk -o NAME,MODEL,SERIAL,SIZE,FSTYPE,PARTLABEL,MOUNTPOINTS
swapon --show
nix copy --no-check-sigs --from "$cache" "$disko"
```

Run Disko on its own and confirm the exact disk ID:

```bash
"$disko/bin/disko-destroy-format-mount"
```

Verify all five mounts and subvolumes:

```bash
swap=/dev/disk/by-partlabel/disk-torvalds-swap
swapon --show=NAME --noheadings | grep -Fxq "$(readlink -f "$swap")" || swapon "$swap"
for m in /mnt /mnt/boot /mnt/home/jungblee /mnt/nix /mnt/persist; do mountpoint -q "$m"; done
test "$(findmnt -no FSROOT -M /mnt)" = /@root
test "$(findmnt -no FSROOT -M /mnt/home/jungblee)" = /@home
test "$(findmnt -no FSROOT -M /mnt/nix)" = /@nix
test "$(findmnt -no FSROOT -M /mnt/persist)" = /@persist
chmod 0755 /mnt /mnt/home /mnt/nix /mnt/persist
swapon --show
```

Restore `/home/jungblee` whole onto `@home` and only the staged system paths
onto `@persist`:

```bash
gid=$(stat -c %g "$H")
hmode=$(stat -c %a "$H")
rsync -aHAXSx --numeric-ids "$H/" /mnt/home/jungblee/
chown 1000:"$gid" /mnt/home/jungblee
chmod "$hmode" /mnt/home/jungblee

install -d -m 0700 "$P/secrets"
install -m 0600 "$B/jungblee.hash" "$P/secrets/jungblee.hash"
while read -r kind path; do
  if [[ -e $S$path ]]; then
    test ! -L "$S$path"
    rsync -aHAXSR --numeric-ids "$S/.$path" "$P/"
  elif [[ $kind == f ]]; then
    echo "Missing file, not created: $path"
  else
    mkdir -p "$P$path"
  fi
done < /backup/stage/restore-paths

rm -f "$P/var/lib/systemd/linger/guest" \
  "$P/var/lib/AccountsService/"{users,icons}/guest \
  "$P/var/lib/hjem/manifest-guest.json" \
  "$P/var/lib/hjem/actions-guest.json"
rm -rf "$P/var/lib/hjem/gc-roots-guest"
chmod 0700 "$P/etc/age" "$P/var/lib/workstation-backup-secrets"
chmod 0600 "$P/etc/age/host.key"
cmp "$S/etc/machine-id" "$P/etc/machine-id"
cmp "$S/etc/age/host.key" "$P/etc/age/host.key"
cmp "$H/orion-t3-recovery.agekey" /mnt/home/jungblee/orion-t3-recovery.agekey
cmp "$B/jungblee.hash" "$P/secrets/jungblee.hash"
sync
```

Install the staged system offline (zero evaluation or download). Note: an
`agenix` message during `nixos-install` about missing `/etc/age/host.key` inside
the chroot is expected and harmless because `/etc/age` is mounted by
`preservation` in initrd on real boot.

```bash
chmod 0755 /mnt /mnt/home /mnt/nix /mnt/persist
for m in /mnt /mnt/home /mnt/nix /mnt/persist; do test "$(stat -c %a "$m")" = 755; done
nix copy --no-check-sigs --from "$cache" --to /mnt "$toplevel"
nixos-install --root /mnt --no-root-passwd --no-channel-copy \
  --system "$toplevel" --option substitute false
for m in /mnt /mnt/home /mnt/nix /mnt/persist; do test "$(stat -c %a "$m")" = 755; done
test "$(readlink /mnt/nix/var/nix/profiles/system-1-link)" = "$toplevel"
ls /mnt/boot/loader/entries/*.conf
sync
swapoff "$swap"
umount -R /mnt
umount /backup
reboot
```

## If something fails

| When | What to do |
| --- | --- |
| Before Disko | Reboot into ext4. The SSD was mounted read-only. |
| During Disko, restore, or install | Stay in the Live USB and keep `/backup`. Re-run Step 2 and the variable block of Step 3, then repeat Step 4 from Disko (or only restore/install once all 5 mounts check out). |
| New system fails to boot | **Photograph the console screen first** — if `rotate-root` or an initrd mount fails, nothing is written to `/persist/var/log/journal`. Then boot the Live USB, mount `@root`, `@home`, `@nix`, `@persist`, and ESP under `/mnt`, inspect stage-2 logs (`journalctl -D /mnt/persist/var/log/journal`) if it reached stage 2, and repair without rerunning Disko. |
| Return to ext4 | Follow the full ext4 rollback block below from the Live USB. Excluded Steam games (`steamapps/common`) are not in `/backup` and must be re-downloaded via Steam. |

### Full rollback to ext4 (from the Live USB with `/backup` mounted)

```bash
set -euo pipefail
disk=/dev/disk/by-id/nvme-KIOXIA-EXCERIA_PRO_SSD_148B4144KN26
B=/backup/torvalds-ext4
S=$B/root
test -s /backup/stage/torvalds-ext4.sfdisk
swapoff -a || true
umount -R /mnt 2>/dev/null || true
sfdisk "$disk" < /backup/stage/torvalds-ext4.sfdisk
partprobe "$disk"
udevadm settle
# Confirm partition numbers match the restored table (typically p1=ESP, p2=ext4).
lsblk -o NAME,SIZE,PARTTYPE,PARTLABEL "$disk"
esp="${disk}-part1"
root="${disk}-part2"
mkfs.vfat -F 32 -i 67493E23 "$esp"
mkfs.ext4 -F -U 236e9a2a-e633-43b4-be0e-027004e9d2e9 "$root"
mount "$root" /mnt
rsync -aHAXS --numeric-ids "$S/" /mnt/
mkdir -p /mnt/boot /mnt/swap
mount -o umask=0077 "$esp" /mnt/boot
rsync -rt "$B/esp/" /mnt/boot/
fallocate -l 32G /mnt/swap/swapfile
chmod 0600 /mnt/swap/swapfile
mkswap /mnt/swap/swapfile
nixos-enter --root /mnt -c \
  'NIXOS_INSTALL_BOOTLOADER=1 /nix/var/nix/profiles/system/bin/switch-to-configuration boot'
sync
umount -R /mnt
umount /backup
reboot
```

## 5. Verify two cold boots

1. **Mounts, swap, and system services:**
   ```bash
   systemctl --failed
   journalctl -b -u rotate-root -u 'hjem-*'
   for m in / /home/jungblee /nix /persist /boot; do findmnt -M "$m"; done
   swapon --show
   ls -d /run/rotate-root.* 2>/dev/null || echo "clean"
   sudo test -s /run/agenix/tailscale-cloudflare-dns && echo "agenix ok"
   test -e /etc/ssh/ssh_config && echo "ssh_config ok"
   ```
   Expected: `0 loaded units listed`, `findmnt` shows `@root`, `@home`, `@nix`,
   `@persist`, and `vfat`, `swapon` shows zram (priority 10) + 32 GiB swap
   partition (priority -1), `clean`, `agenix ok`, `ssh_config ok`.
2. **User session & devices:** verify password login, `sudo -v`,
   `fprintd-list jungblee`, `tailscale status`, saved Wi-Fi, Bluetooth,
   1Password, Obsidian `SecondBrain`, Zed, Zen, T3, Claude (`claude auth status`),
   and Hjem symlinks. If Aven's daemon references an old store path, run
   `host-setup aven --daemon-only`. To enable automatic AC-gated daily
   workstation backups to Vega, run `sudo host-setup-workstation-backup`.
3. **CRITICAL — Do NOT run plain `nh os switch` yet!**
   `NH_OS_FLAKE` defaults to `github:jungbl33/nixconf/push-mlnyurqqulwu`, which
   still carries `torvalds`'s old ext4 hardware configuration until we land this
   Btrfs topic after you confirm two clean boots. If you need to rebuild before
   then, point explicitly at the Btrfs checkout:
   ```bash
   sudo nixos-rebuild switch --flake path:/path/to/btrfs-checkout#torvalds
   ```
4. **Reboot test:** create `/tmp/ephemeral-test`, `~/durable-home-test`, and
   log into `guest` to create `/home/guest/guest-test`. Reboot. Confirm
   `~/durable-home-test` survived on `@home`, while `/tmp/ephemeral-test` and
   `/home/guest/guest-test` vanished completely and `journalctl --list-boots`
   shows both boots.
