#!/usr/bin/env bash
# Runs rotate-root.sh against directories standing in for Btrfs subvolumes.
# This proves its control flow and safety checks, not kernel Btrfs behavior.
set -euo pipefail
rotate_script=$1
test_dir=$(mktemp -d)
trap 'rm -rf -- "$test_dir"' EXIT
export fixture=$test_dir/top
export state=$test_dir/state

mktemp() { echo "$fixture"; }
mount() { [[ $* == "-t btrfs -o subvolid=5,compress=zstd,noatime /dev/mock $fixture" ]]; }
umount() { [[ $* == "$fixture" ]] && touch "$state/unmounted"; }
# The real mount point is empty once unmounted. The fixture is not.
rmdir() { [[ $* == "$fixture" && -e $state/unmounted ]] && touch "$state/removed"; }
btrfs() {
    echo "$*" >> "$state/log"
    case "$1 $2" in
        'subvolume show') [[ -f $3/subvolume ]] ;;
        'subvolume create') mkdir "$3" && touch "$3/subvolume" ;;
        'subvolume delete')
            [[ $3 == -R && $4 == "$fixture/@root" ]] || return 1
            rm -r -- "$4"
            touch "$state/deleted"
            ;;
        *) return 1 ;;
    esac
}
export -f mktemp mount umount rmdir btrfs

reset_fixture() {
    local name
    rm -rf -- "$fixture" "$state"
    mkdir -p "$fixture" "$state"
    for name in @root @home @nix @persist; do
        btrfs subvolume create "$fixture/$name"
    done
    touch "$fixture/@root/previous"
    touch "$fixture/@home/keep"
    : > "$state/log"
}
cleaned_up() { [[ -e $state/unmounted && -e $state/removed ]]; }
rotate() { bash "$rotate_script" /dev/mock; }
must_fail() { if "$@"; then echo "Unexpected success: $*" >&2; exit 1; fi; }

# Normal boot: deletes @root directly, creates a fresh 0755 @root, leaves @home
# and sibling subvolumes untouched, and never creates @old_roots.
reset_fixture
(umask 077 && rotate)
cleaned_up
test -e "$state/deleted"
test -e "$fixture/@root/subvolume"
test ! -e "$fixture/@root/previous"
test "$(stat -c %a "$fixture/@root")" = 755
test -e "$fixture/@home/keep"
test ! -e "$fixture/@old_roots"

# An interrupted earlier reset leaves no @root to delete.
reset_fixture
rm -r "$fixture/@root"
rotate
cleaned_up
test ! -e "$state/deleted"
test -e "$fixture/@root/subvolume"

# Symlinked or non-subvolume guards refuse before deleting @root.
for name in @root @home @nix @persist; do
    reset_fixture
    mv "$fixture/$name" "$fixture/real"
    ln -s real "$fixture/$name"
    must_fail rotate
    cleaned_up
    test ! -e "$state/deleted"
    test -e "$fixture/@root/previous"
    test -L "$fixture/$name"
done

for name in @home @nix @persist; do
    reset_fixture
    rm "$fixture/$name/subvolume"
    must_fail rotate
    cleaned_up
    test ! -e "$state/deleted"
    test -e "$fixture/@root/previous"
done
