#!/usr/bin/env bash
# Runs the real tmpfiles rules and keyfile sweep against a scratch root.
set -euo pipefail
tmpfiles=$1
rules=$2
nmcli=$3
guard=$4
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT

# Map guest to the build user, which cannot chown to anyone else.
mkdir -p "$root/etc/tmpfiles.d"
cp "$rules" "$root/etc/tmpfiles.d/guest.conf"
echo "guest:x:$(id -u):$(id -g)::/home/guest:/bin/sh" > "$root/etc/passwd"
echo "guest:x:$(id -g):" > "$root/etc/group"
journal=$root/var/log/journal/0123
mkdir -p "$journal" "$root"/var/lib/{hjem/gc-roots-guest/x,AccountsService/{users,icons}}
mkdir -p "$root/home/guest/.config/app" "$root/home/jungblee"
doomed=(
    "$root/home/guest/.secret" "$root/home/guest/.config/app/file" "$root/home/guest/file"
    "$root"/var/lib/hjem/{manifest,actions}-guest.json
    "$root"/var/lib/AccountsService/{users,icons}/guest
    "$journal"/user-1999.journal "$journal"/user-1999@1-2.journal "$journal"/user-1999@1-2.journal~
)
safe=(
    "$root/home/jungblee/.secret" "$root/var/lib/hjem/manifest-jungblee.json"
    "$root"/var/lib/AccountsService/{users,icons}/jungblee
    "$journal"/user-1000.journal "$journal"/system.journal
)
touch "${doomed[@]}" "${safe[@]}"

# A live switch runs the same rules without --boot.
"$tmpfiles" --root="$root" --create --remove
for path in "${doomed[@]}" "${safe[@]}"; do test -e "$path"; done
"$tmpfiles" --root="$root" --create --remove --boot
for path in "${doomed[@]}"; do test ! -e "$path"; done
for path in "${safe[@]}"; do test -e "$path"; done
test ! -e "$root/var/lib/hjem/gc-roots-guest"
test -z "$(ls -A "$root/home/guest")"
test "$(stat -c %a "$root/home/guest")" = 700

# NetworkManager keyfiles, written by the real serializer.
profiles=$root/profiles
mkdir "$profiles"
keyfile() {
    "$nmcli" --offline connection add type wifi ifname wlan0 con-name test ssid test \
        connection.permissions "$1"
}
keyfile user:guest > "$profiles/guest wifi.nmconnection"
keyfile user:guest > "$profiles/no-extension"
keyfile user:other,user:guest > "$profiles/shared.nmconnection"
keyfile user:jungblee > "$profiles/owner.nmconnection"
keyfile user:guest2 > "$profiles/guest2.nmconnection"
keyfile "" > "$profiles/system.nmconnection"
grep -Fxq 'permissions=user:guest:;' "$profiles/no-extension"
# The format also permits a description in the third field.
sed 's/^permissions=.*/permissions=user:guest:desc;/' "$profiles/no-extension" > "$profiles/described"
keyfile user:guest > "$root/target"
ln -s "$root/target" "$profiles/link"

sed -e "s|/etc/NetworkManager/system-connections|$profiles|" \
    -e "s|/run/guest-keyfiles-cleaned|$root/marker|" "$guard" > "$root/guard"
bash "$root/guard"
test "$(ls "$profiles")" = "$(printf '%s\n' guest2.nmconnection link owner.nmconnection system.nmconnection)"
test -e "$root/target"
# Later restarts within the same boot leave live profiles alone.
keyfile user:guest > "$profiles/later"
bash "$root/guard"
test -e "$profiles/later"
# A missing directory must not stop NetworkManager.
rm -r "$profiles" "$root/marker"
bash "$root/guard"
