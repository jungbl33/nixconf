{
  pkgs,
  lib,
  t3CodePackage,
  t3DesktopElectron,
  t3State,
  listenPort,
}:
let
  # Only libsecret from T3's cached closure; no host libc/glib injection.
  secret = lib.findFirst (
    p: lib.getName p == "libsecret"
  ) (throw "The cached desktop must declare libsecret.") t3CodePackage.unwrapped.buildInputs;
  package =
    assert lib.assertMsg (
      t3CodePackage.version == "0.1.2"
    ) "Re-review the pinned T3 native correction before updating.";
    pkgs.runCommand "t3code-orion-session-${t3CodePackage.version}"
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
        meta.mainProgram = "t3code-orion-session";
      }
      ''
        ${lib.getExe pkgs.python3} ${./t3-desktop-overlay.py} \
          ${t3CodePackage.unwrapped.desktop}/libexec/t3code "$out/libexec/t3code"
        mkdir -p "$out/bin"
        makeWrapper ${lib.getExe t3DesktopElectron} "$out/bin/t3code-orion-session" \
          --add-flags "$out/libexec/t3code/apps/desktop" \
          --prefix PATH : ${lib.escapeShellArg (lib.makeBinPath t3CodePackage.providerPackages)} \
          --inherit-argv0
      '';
  prepare = pkgs.writeShellApplication {
    name = "t3-orion-desktop-prepare";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.iproute2
      pkgs.jq
    ];
    text = ''
      # Refuse a second owner before touching mutable settings.
      listeners="$(ss -H -ltn 'sport = :${toString listenPort}')"
      if test -n "$listeners"; then
        echo 'The Orion backend port is occupied; do not start a second owner.' >&2
        exit 1
      fi
      directory=${lib.escapeShellArg "${t3State}/userdata"}
      install -d -m 0700 "$directory"
      settings="$directory/desktop-settings.json"
      input=(--null-input)
      if test -e "$settings" || test -L "$settings"; then
        if ! test -f "$settings" || test -L "$settings" || ! test -O "$settings"; then
          echo 'Desktop settings must be an owned regular file, never a symlink.' >&2
          exit 1
        fi
        jq -e 'type == "object"' "$settings" >/dev/null
        input=("$settings")
      fi
      temporary="$(mktemp "$directory/.desktop-settings.XXXXXX")"
      trap 'rm -f "$temporary"' EXIT
      jq '(. // {}) * {
        localEnvironmentEnabled: true, linuxPasswordStore: "gnome-libsecret",
        serverExposureMode: "local-only", tailscaleServeEnabled: false
      }' "''${input[@]}" >"$temporary"
      chmod 0600 "$temporary"
      mv -f "$temporary" "$settings"
    '';
  };
  waitForKeyring = pkgs.writeShellApplication {
    name = "t3-orion-wait-for-keyring";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.glib.bin
    ];
    text = ''
      test -n "''${DISPLAY:-}"
      echo 'Waiting for an unlocked persistent default keyring; unlock the login keyring through SSH.'
      while true; do
        # Address the current unique owner: observing readiness must never
        # auto-start a second daemon while the human initializes/unlocks it.
        owner="$(gdbus call --session --timeout 5 --dest org.freedesktop.DBus \
          --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.GetNameOwner \
          org.freedesktop.secrets 2>/dev/null | cut -d "'" -f 2 || true)"
        alias=""
        if test -n "$owner"; then
          alias="$(gdbus call --session --timeout 5 --dest "$owner" \
            --object-path /org/freedesktop/secrets \
            --method org.freedesktop.Secret.Service.ReadAlias default 2>/dev/null || true)"
        fi
        collection="$(printf '%s' "$alias" | cut -d "'" -f 2)"
        case "$collection" in
          /org/freedesktop/secrets/collection/session) ;;
          /org/freedesktop/secrets/collection/*)
            locked="$(gdbus call --session --timeout 5 --dest "$owner" \
              --object-path "$collection" --method org.freedesktop.DBus.Properties.Get \
              org.freedesktop.Secret.Collection Locked 2>/dev/null || true)"
            if test "$locked" = '(<false>,)'; then break; fi
            ;;
        esac
        sleep 2
      done
    '';
  };
in
{
  inherit package prepare waitForKeyring;
  libraryPath = "${secret.out}/lib";
}
