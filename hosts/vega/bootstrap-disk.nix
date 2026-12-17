{ pkgs }:
pkgs.writeShellScript "vega-bootstrap-disk" ''
  set -euo pipefail
  export PATH="${
    pkgs.lib.makeBinPath [
      pkgs.coreutils
      pkgs.e2fsprogs
      pkgs.parted
      pkgs.systemd
      pkgs.util-linux
    ]
  }:$PATH"

  # Guard: this destructive bootstrap script may only run inside the RAM-backed
  # NixOS kexec installer, never on a booted disk root.
  root_fstype="$(findmnt -n -o FSTYPE /)"
  if [[ "$root_fstype" != "tmpfs" ]]; then
    printf 'vega-bootstrap-disk: refusing to run with / on %s (expected tmpfs installer)\n' "$root_fstype" >&2
    exit 1
  fi

  if [[ ! -b /dev/vda ]] || [[ ! -b /dev/vdb ]]; then
    printf 'vega-bootstrap-disk: expected both /dev/vda (OS) and /dev/vdb (2 TB data)\n' >&2
    exit 1
  fi

  # Unmount any leftover mounts from a prior failed attempt.
  umount -R /mnt 2>/dev/null || true
  swapoff -a 2>/dev/null || true

  # Partition /dev/vda (60 GB OS disk): GPT + 1 MiB BIOS boot + ext4 root.
  for part in /dev/vda[0-9]*; do
    if [[ -b "$part" ]]; then
      wipefs -a "$part"
    fi
  done
  wipefs -a /dev/vda
  parted -s /dev/vda -- \
    mklabel gpt \
    mkpart bios_grub 1MiB 2MiB \
    set 1 bios_grub on \
    mkpart vega-root ext4 2MiB 100%
  partprobe /dev/vda || true
  udevadm settle
  mkfs.ext4 -F -L vega-root /dev/vda2

  # Partition /dev/vdb (2 TB data disk) ONLY when completely blank so any
  # future OS reinstall never destroys existing data on vega-data.
  if [[ -z "$(blkid /dev/vdb /dev/vdb1 2>/dev/null || true)" ]]; then
    parted -s /dev/vdb -- \
      mklabel gpt \
      mkpart vega-data ext4 1MiB 100%
    partprobe /dev/vdb || true
    udevadm settle
    # Reserve 1% instead of 5% on the 2 TB data volume (~80 GB reclaimed).
    mkfs.ext4 -F -L vega-data -m 1 /dev/vdb1
  else
    printf 'vega-bootstrap-disk: existing filesystem/partition detected on /dev/vdb; preserving data disk\n'
  fi

  udevadm settle
  mkdir -p /mnt
  mount /dev/disk/by-label/vega-root /mnt
  mkdir -p /mnt/srv
  mount -o noatime /dev/disk/by-label/vega-data /mnt/srv
''
