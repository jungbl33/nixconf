{
  pkgs,
  lib,
  t3CodePackage,
  t3State,
  listenPort,
  writeCheckedJsonFile,
  keyringPasswordFile ? null,
}:
let
  # Only libsecret from T3's cached closure; no host libc/glib injection.
  secret = lib.findFirst (
    p: lib.getName p == "libsecret"
  ) (throw "The cached desktop must declare libsecret.") t3CodePackage.unwrapped.buildInputs;
  python = pkgs.python3.withPackages (packages: [ packages.pygobject3 ]);
  unlockKeyring = pkgs.writeShellApplication {
    name = "t3-orion-unlock-keyring";
    text = ''
      exec ${lib.getExe python} ${./unlock-keyring.py} "$@"
    '';
  };
in
{
  inherit unlockKeyring;
  libraryPath = "${secret.out}/lib";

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
      ${writeCheckedJsonFile}
      write_checked_json_file "$directory/desktop-settings.json" \
        '(. // {}) * {
          localEnvironmentEnabled: true, linuxPasswordStore: "gnome-libsecret",
          serverExposureMode: "local-only", tailscaleServeEnabled: false
        }'
    '';
  };
  waitForKeyring = pkgs.writeShellApplication {
    name = "t3-orion-wait-for-keyring";
    runtimeInputs = lib.optionals (keyringPasswordFile == null) [
      pkgs.coreutils
      pkgs.glib.bin
    ];
    text =
      if keyringPasswordFile != null then
        ''
          exec ${lib.getExe unlockKeyring} ${lib.escapeShellArg keyringPasswordFile}
        ''
      else
        ''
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
}
