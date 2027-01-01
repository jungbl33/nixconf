#!/usr/bin/env bash
# Runs in the initrd before sysroot.mount. Deletes the disposable @root
# subvolume and creates a fresh 0755 @root; @home, @nix, and @persist stay
# untouched on sibling subvolumes.
set -euo pipefail
umask 022

top=$(mktemp -d /run/rotate-root.XXXXXXXX)
trap 'umount "$top" || :; rmdir "$top" || :' EXIT
mount -t btrfs -o subvolid=5,compress=zstd,noatime "$1" "$top"

require_subvolume() {
    if [[ -L $1 ]] || ! btrfs subvolume show "$1" >/dev/null; then
        echo "Refusing to reset with invalid subvolume: $1" >&2
        exit 1
    fi
}

require_subvolume "$top/@home"
require_subvolume "$top/@nix"
require_subvolume "$top/@persist"
if [[ -e $top/@root || -L $top/@root ]]; then
    require_subvolume "$top/@root"
    btrfs subvolume delete -R "$top/@root"
fi
btrfs subvolume create "$top/@root"
