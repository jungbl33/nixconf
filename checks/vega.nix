{
  lib,
  pkgs,
  vega,
}:
let
  cfg = vega.config;
  wan = cfg.systemd.network.networks."10-wan";
  bootstrapDisk = import ../hosts/vega/bootstrap-disk.nix { inherit pkgs; };
  routeGateways = map (r: {
    inherit (r) Gateway GatewayOnLink;
  }) wan.routes;
  tailscaleIf = cfg.services.tailscale.interfaceName;
  atticSvc = cfg.systemd.services.atticd;
  morningSvc = cfg.systemd.services.vega-morning-build;
  morningTimer = cfg.systemd.timers.vega-morning-build;
  findSysPkg =
    name:
    lib.findFirst (
      pkg: (pkg ? pname || pkg ? name) && lib.getName pkg == name
    ) null cfg.environment.systemPackages;
  hostSetupPkg = findSysPkg "host-setup";
  hostSetupTailscale = findSysPkg "host-setup-tailscale";
  hostSetupAttic = findSysPkg "host-setup-attic";
  hostSetupMorning = findSysPkg "host-setup-morning-builder";
  hostSetupMail = findSysPkg "host-setup-mail";
  stalwartSvc = cfg.systemd.services.stalwart;
  bulwarkSvc = cfg.systemd.services.bulwark;
  mailBackup = cfg.services.restic.backups.vega-mail;
  mailBackupSvc = cfg.systemd.services.restic-backups-vega-mail;
  mailBackupCommands = mailBackupSvc.serviceConfig.ExecStart;
  mailPrepareParts = lib.splitString "stop stalwart.service" mailBackup.backupPrepareCommand;
  beforeMailStop = builtins.head mailPrepareParts;
  mailUnlock = builtins.unsafeDiscardStringContext "${lib.getExe mailBackup.package} --repo ${mailBackup.repository} --password-file ${mailBackup.passwordFile} unlock || exit 1";
  mailMaintenance = cfg.services.restic.backups.vega-mail-maintenance;
  mailMaintenanceSvc = cfg.systemd.services.restic-backups-vega-mail-maintenance;
  mailMaintenanceTimer = cfg.systemd.timers.restic-backups-vega-mail-maintenance.timerConfig;
  vegaClosedMail =
    (vega.extendModules {
      modules = [
        {
          vega.mail.openPublicMailPorts = lib.mkForce false;
          vega.mail.exposeBulwarkPublicly = lib.mkForce false;
        }
      ];
    }).config;
  vegaHostSetupBin = pkgs.symlinkJoin {
    name = "vega-host-setup-bin";
    paths = [
      hostSetupPkg
      hostSetupTailscale
      hostSetupAttic
      hostSetupMorning
      hostSetupMail
    ];
  };
in
assert lib.assertMsg (lib.all (
  entry: entry.assertion
) cfg.assertions) "Vega host assertions must all pass.";
assert lib.assertMsg (
  cfg.boot.loader.grub.enable && cfg.boot.loader.grub.device == "/dev/vda"
) "Vega must use BIOS GRUB on /dev/vda.";
assert lib.assertMsg (
  cfg.networking.hostName == "vega" && !cfg.networking.useDHCP && cfg.networking.useNetworkd
) "Vega must use static systemd-networkd networking.";
assert lib.assertMsg (
  wan.matchConfig.MACAddress == "00:5f:c4:f1:4a:51"
) "Vega WAN must match the verified Virtio NIC MAC address.";
assert lib.assertMsg (
  wan.address == [
    "141.98.198.207/24"
    "2403:71c0:2000:147c::a/64"
  ]
) "Vega WAN addresses must match the verified IPv4 and IPv6 allocations.";
assert lib.assertMsg (
  routeGateways == [
    {
      Gateway = "141.98.198.1";
      GatewayOnLink = true;
    }
    {
      Gateway = "2403:71c0:2000::1";
      GatewayOnLink = true;
    }
  ]
) "Vega IPv4 and IPv6 gateways must both set GatewayOnLink.";
assert lib.assertMsg (
  cfg.fileSystems."/".device == "/dev/disk/by-label/vega-root"
  && cfg.fileSystems."/srv".device == "/dev/disk/by-label/vega-data"
  && builtins.elem "nofail" cfg.fileSystems."/srv".options
  && builtins.elem "noatime" cfg.fileSystems."/srv".options
) "Vega filesystems must separate vega-root and nofail vega-data (/srv).";
assert lib.assertMsg (
  cfg.zramSwap.enable && cfg.zramSwap.algorithm == "zstd"
) "Vega must enable zstd zramSwap.";
assert lib.assertMsg (
  cfg.services.openssh.enable
  && cfg.services.openssh.settings.PasswordAuthentication == false
  && cfg.services.openssh.settings.PermitRootLogin == "prohibit-password"
  && cfg.users.users.jungblee.openssh.authorizedKeys.keys != [ ]
) "Vega must enforce key-only SSH with operator authorized key.";
assert lib.assertMsg (
  cfg.services.tailscale.enable
  && cfg.networking.firewall.enable
  && !(builtins.elem tailscaleIf cfg.networking.firewall.trustedInterfaces)
) "Vega must run Tailscale with firewall enabled and tailscale0 untrusted.";
assert lib.assertMsg (
  cfg.services.atticd.enable
  && cfg.services.atticd.settings.storage.type == "local"
  && cfg.services.atticd.settings.storage.path == "/srv/attic/storage"
  && cfg.services.atticd.settings.chunking.nar-size-threshold == 0
  && atticSvc.serviceConfig.DynamicUser == false
  && atticSvc.unitConfig.ConditionPathExists == "/var/lib/atticd-secrets/atticd.env"
  && builtins.elem "/srv" atticSvc.unitConfig.RequiresMountsFor
  && !(builtins.elem 8080 cfg.networking.firewall.allowedTCPPorts)
  && builtins.elem 8080 (cfg.networking.firewall.interfaces.${tailscaleIf}.allowedTCPPorts or [ ])
) "Vega Attic must store chunks on /srv/attic/storage and open port 8080 strictly on tailscale0.";
assert lib.assertMsg (
  morningTimer.timerConfig.OnCalendar == "*-*-* 05:00:00"
  && morningTimer.timerConfig.Persistent == false
  && morningSvc.unitConfig.ConditionPathExists == "/var/lib/vega-morning-build/xdg/attic/config.toml"
  && builtins.elem "https://noctalia.cachix.org" cfg.nix.settings.extra-substituters
  && hostSetupAttic != null
  && hostSetupMorning != null
) "Vega morning builder timer, guards, cache trust, and host-setup helpers must be wired.";
assert lib.assertMsg (
  !(vega.options ? home-manager)
) "Vega Phase 1/2 must stay decoupled from Home Manager and workstation AI CLIs.";
assert lib.assertMsg
  (
    cfg.vega.mail.openPublicMailPorts == true
    && cfg.vega.mail.exposeBulwarkPublicly == true
    && cfg.vega.mail.mailDomain == "mx.jungbl33.com"
    && cfg.vega.mail.webmailDomain == "mail.jungbl33.com"
    && cfg.services.caddy.enable
    && !cfg.services.caddy.openFirewall
    && cfg.security.acme.certs ? "mx.jungbl33.com"
    && cfg.security.acme.certs."mx.jungbl33.com".group == "mail-certs"
    && cfg.security.acme.certs."mx.jungbl33.com".webroot == "/var/lib/acme-challenge"
    && lib.all (p: builtins.elem p cfg.networking.firewall.allowedTCPPorts) [
      25
      80
      443
      465
      993
    ]
    && !(builtins.elem 9108 cfg.networking.firewall.allowedTCPPorts)
    && builtins.elem 9108 (cfg.networking.firewall.interfaces.${tailscaleIf}.allowedTCPPorts or [ ])
    && !(cfg.systemd.services ? stalwart-admin-tailscale-serve)
    && !(cfg.systemd.services ? bulwark-tailscale-serve)
  )
  "Vega test-domain mail ingress must open 25/80/443/465/993, share mail-certs ACME, and hand Stalwart/Bulwark HTTP to Caddy.";
assert lib.assertMsg
  (
    builtins.elem "/srv" stalwartSvc.unitConfig.RequiresMountsFor
    && builtins.elem "/var/lib/vega-mail-secrets/stalwart-admin-password" stalwartSvc.unitConfig.ConditionPathExists
    && stalwartSvc.serviceConfig.Type == "simple"
    && stalwartSvc.serviceConfig.StateDirectory == "stalwart"
    && builtins.elem "/srv/stalwart" stalwartSvc.serviceConfig.ReadWritePaths
    && builtins.elem "/var/lib/acme/mx.jungbl33.com" stalwartSvc.serviceConfig.ReadOnlyPaths
    && cfg.services.bulwark.enable
    && cfg.services.bulwark.hostname == "127.0.0.1"
    && cfg.services.bulwark.port == 3000
    && cfg.services.bulwark.package.version == "1.26.1"
    && cfg.services.bulwark.settings.jmapServerUrl == "https://mx.jungbl33.com"
    && bulwarkSvc.unitConfig.ConditionPathExists == "/var/lib/vega-mail-secrets/bulwark-session-secret"
    && bulwarkSvc.serviceConfig.DynamicUser == false
    && findSysPkg "stalwart" != null
    && findSysPkg "stalwart-cli" != null
    && findSysPkg "vandelay" != null
    && hostSetupMail != null
  )
  "Vega mail stack must wire NVMe/HDD Stalwart 1.x, shared ACME cert, Bulwark 1.26.1, migration CLIs, and secret guards.";
assert lib.assertMsg (
  builtins.elem "/srv" mailBackupSvc.unitConfig.RequiresMountsFor
  && builtins.elem "/var/lib/vega-mail-secrets/mail-restic-password" mailBackupSvc.unitConfig.ConditionPathExists
  && builtins.elem "/var/lib/stalwart/db" mailBackup.paths
  && builtins.elem "/srv/stalwart/blobs" mailBackup.paths
  && builtins.elem "/var/lib/bulwark" mailBackup.paths
  && mailBackup.backupPrepareCommand != null
  && builtins.length mailPrepareParts == 2
  && lib.hasInfix "show -P ActiveState restic-backups-vega-mail-maintenance.service" beforeMailStop
  && lib.hasInfix "activating|active|deactivating) sleep 5" beforeMailStop
  && lib.hasInfix "done\n${mailUnlock}" beforeMailStop
  && mailBackup.backupCleanupCommand != null
  && mailBackup.pruneOpts == [ ]
  && !mailBackup.runCheck
  && builtins.length mailBackupCommands == 1
  && lib.hasPrefix "${lib.getExe mailBackup.package} backup " (builtins.head mailBackupCommands)
  && !lib.hasInfix "--retry-lock" (builtins.head mailBackupCommands)
) "Vega must stop Stalwart only for the mail snapshot, without waiting on Restic locks.";
assert lib.assertMsg (
  mailMaintenance.repository == mailBackup.repository
  && mailMaintenance.passwordFile == mailBackup.passwordFile
  && mailMaintenance.paths == [ ]
  && mailMaintenance.pruneOpts != [ ]
  && mailMaintenance.runCheck
  && mailMaintenance.checkOpts == [ "--read-data-subset=5%" ]
  && mailMaintenance.backupPrepareCommand == null
  && mailMaintenance.backupCleanupCommand == null
  && builtins.elem "/srv" mailMaintenanceSvc.unitConfig.RequiresMountsFor
  && builtins.elem "/srv/restic/vega-mail/config" mailMaintenanceSvc.unitConfig.ConditionPathExists
  && builtins.elem "/var/lib/vega-mail-secrets/mail-restic-password" mailMaintenanceSvc.unitConfig.ConditionPathExists
  && builtins.elem "restic-backups-vega-mail.service" mailMaintenanceSvc.after
  && builtins.elem "restic-copy-vega-mail-to-r2.service" mailMaintenanceSvc.after
  && mailMaintenanceTimer.OnCalendar == "*-*-* 04:15:00"
  && mailMaintenanceTimer.Persistent
  && mailMaintenanceSvc.serviceConfig.TimeoutStartSec == "2h"
  && lib.hasSuffix " --mark-success mail-maintenance" mailMaintenanceSvc.serviceConfig.ExecStartPost
) "Vega must prune and verify the local mail repository separately with Stalwart online.";
assert lib.assertMsg
  (
    cfg.systemd.services ? restic-copy-vega-mail-to-r2
    && (mailBackupSvc.serviceConfig.ExecStartPost or "") != ""
    && (cfg.systemd.services.restic-copy-vega-mail-to-r2.serviceConfig.ExecStartPost or "") != ""
    && cfg.systemd.services ? vega-mail-health
    && cfg.systemd.timers ? vega-mail-health
    && cfg.systemd.timers ? "acme-renew-mx.jungbl33.com"
    &&
      cfg.systemd.timers."acme-renew-mx.jungbl33.com".timerConfig.Unit
      == "acme-order-renew-mx.jungbl33.com.service"
    && cfg.systemd.services ? "acme-order-renew-mx.jungbl33.com"
    && lib.hasInfix "--acme-renew-unit acme-order-renew-mx.jungbl33.com.service" cfg.systemd.services.vega-mail-health.serviceConfig.ExecStart
    && cfg.users.users ? stalwart-drill
    && cfg.users.users.stalwart-drill.group == "stalwart-drill"
    && (cfg.users.users.stalwart-drill.extraGroups or [ ]) == [ ]
    && builtins.elem "R! /srv/vega-mail-r2-drill/restore - - - -" cfg.systemd.tmpfiles.rules
    && cfg.systemd.services ? vega-mail-r2-restore-drill-cleanup
    && cfg.systemd.services ? vega-mail-r2-restore-drill-fetch
    && cfg.systemd.services ? vega-mail-r2-restore-drill-verify
    && cfg.systemd.timers ? vega-mail-r2-restore-drill
    && builtins.elem "/srv" cfg.systemd.services.vega-mail-r2-restore-drill-fetch.unitConfig.RequiresMountsFor
    && builtins.elem "vega-mail-r2-restore-drill-cleanup.service" cfg.systemd.services.vega-mail-r2-restore-drill-fetch.onFailure
    &&
      cfg.systemd.services.vega-mail-r2-restore-drill-fetch.serviceConfig.EnvironmentFile
      == "/var/lib/vega-restic-secrets/r2-env"
    && cfg.systemd.services.vega-mail-r2-restore-drill-fetch.serviceConfig.ProtectSystem == "strict"
    && builtins.elem "/srv/restic" cfg.systemd.services.vega-mail-r2-restore-drill-fetch.serviceConfig.InaccessiblePaths
    && builtins.elem "/srv/stalwart" cfg.systemd.services.vega-mail-r2-restore-drill-fetch.serviceConfig.InaccessiblePaths
    && builtins.elem "/var/lib/stalwart" cfg.systemd.services.vega-mail-r2-restore-drill-fetch.serviceConfig.InaccessiblePaths
    && builtins.elem "/var/lib/vega-mail-secrets" cfg.systemd.services.vega-mail-r2-restore-drill-fetch.serviceConfig.InaccessiblePaths
    && builtins.elem "/srv" cfg.systemd.services.vega-mail-r2-restore-drill-verify.unitConfig.RequiresMountsFor
    && builtins.elem "vega-mail-r2-restore-drill-cleanup.service" cfg.systemd.services.vega-mail-r2-restore-drill-verify.onFailure
    && cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.PrivateNetwork == true
    && cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.PrivateIPC == true
    && cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.PrivateDevices == true
    && cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.ProtectHome == true
    && cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.ProtectSystem == "strict"
    && cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.ProtectProc == "invisible"
    && cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.ProcSubset == "pid"
    && builtins.elem "/srv/stalwart:ro" cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.TemporaryFileSystem
    && builtins.elem "/srv/vega-mail-r2-drill/restore/srv/stalwart/blobs:/srv/stalwart/blobs" cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.BindReadOnlyPaths
    && builtins.elem "/dev/null:/etc/resolv.conf" cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.BindReadOnlyPaths
    && builtins.elem "/var/lib/vega-restic-secrets" cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.InaccessiblePaths
    && builtins.elem "/run/systemd/resolve" cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.InaccessiblePaths
    && builtins.elem "/run/nscd" cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.InaccessiblePaths
    && builtins.elem "/run/dbus" cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.InaccessiblePaths
    && builtins.elem "/run/tailscale" cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.InaccessiblePaths
    && builtins.elem "vega-mail-r2-restore-drill-fetch.service" cfg.systemd.services.vega-mail-r2-restore-drill-verify.requires
    && (cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.ExecStartPost or "") != ""
    && (cfg.systemd.services.vega-mail-r2-restore-drill-verify.serviceConfig.ExecStopPost or "") != ""
    &&
      cfg.systemd.timers.vega-mail-r2-restore-drill.timerConfig.Unit
      == "vega-mail-r2-restore-drill-verify.service"
    && cfg.systemd.timers.vega-mail-r2-restore-drill.timerConfig.Persistent == true
    && findSysPkg "vega-mail-health" != null
    && findSysPkg "vega-mail-restore-drill" != null
  )
  "Vega mail backup must wire health reporting, optional R2 off-site copy and the isolated weekly R2 restore drill.";
assert lib.assertMsg
  (
    !vegaClosedMail.services.caddy.enable
    && vegaClosedMail.services.bulwark.settings.jmapServerUrl == "https://vega.tail40b338.ts.net:8081"
    && vegaClosedMail.systemd.services ? stalwart-admin-tailscale-serve
    && vegaClosedMail.systemd.services ? bulwark-tailscale-serve
    && lib.all (p: !(builtins.elem p vegaClosedMail.networking.firewall.allowedTCPPorts)) [
      25
      80
      443
      465
      993
    ]
    && !(builtins.elem 9108 (
      vegaClosedMail.networking.firewall.interfaces.${tailscaleIf}.allowedTCPPorts or [ ]
    ))
  )
  "Closing vega.mail public ingress must keep WAN mail/web ports closed and route Bulwark over Tailscale.";
pkgs.runCommand "vega-contract" { } ''
  test -f ${bootstrapDisk}
  test -x ${bootstrapDisk}
  ${pkgs.bash}/bin/bash -n ${bootstrapDisk}

  # Verify host-setup discovery and flag guardrails for Vega's setup commands.
  export HOME="$TMPDIR/vega-home"
  mkdir -p "$HOME"
  list_out="$(PATH="${vegaHostSetupBin}/bin" host-setup)"
  for cmd in host-setup-tailscale host-setup-attic host-setup-morning-builder host-setup-mail; do
    row="$(${pkgs.gnugrep}/bin/grep -E "^[[:space:]]*$cmd[[:space:]]+[^[:space:]].*$" <<<"$list_out")"
    if ${pkgs.gnugrep}/bin/grep -qF "(no description)" <<<"$row"; then
      echo "vega: missing # host-setup description for $cmd" >&2
      exit 1
    fi
    PATH="${vegaHostSetupBin}/bin" "$cmd" --help >/dev/null
    rc=0
    PATH="${vegaHostSetupBin}/bin" "$cmd" --bogus-flag >/dev/null 2>&1 || rc=$?
    if [ "$rc" -ne 2 ]; then
      echo "vega: $cmd --bogus-flag exited $rc (expected 2)" >&2
      exit 1
    fi
  done
  rc=0
  PATH="${vegaHostSetupBin}/bin" host-setup-attic --status --rotate-builder-token >/dev/null 2>&1 || rc=$?
  test "$rc" -eq 2
  rc=0
  PATH="${vegaHostSetupBin}/bin" host-setup-mail --status --check >/dev/null 2>&1 || rc=$?
  test "$rc" -eq 2
  PATH="${vegaHostSetupBin}/bin" host-setup-mail --help | ${pkgs.gnugrep}/bin/grep -qF -- "--setup-relay"
  PATH="${vegaHostSetupBin}/bin" host-setup-mail --help | ${pkgs.gnugrep}/bin/grep -qF -- "--setup-r2"

  # Validate stalwart.service unit syntax (catches quoting/ExecStart regressions before switch).
  verify_out="$(${pkgs.systemd}/bin/systemd-analyze verify ${
    lib.escapeShellArg (toString cfg.systemd.units."stalwart.service".unit)
  }/stalwart.service 2>&1 || true)"
  if ${pkgs.gnugrep}/bin/grep -qiE 'fatal error|bad unit file setting|Unbalanced quoting' <<<"$verify_out"; then
    echo "vega: stalwart.service failed systemd-analyze verify:" >&2
    echo "$verify_out" >&2
    exit 1
  fi

  # Validate public Caddyfile adaptation (ACME HTTP-01 webroot + Stalwart/Bulwark proxies + Tailscale health JSON).
  ${lib.getExe pkgs.caddy} adapt --adapter caddyfile --config ${lib.escapeShellArg (toString cfg.services.caddy.configFile)} > vega-mail-caddy.json
  ${lib.getExe pkgs.jq} -e '
    (.apps.http.servers | to_entries | length > 0)
    and any(.. | objects; .match? == [{path: ["/.well-known/acme-challenge/*"]}] and any(.. | objects; .handler? == "file_server"))
    and any(.. | objects; .handler? == "reverse_proxy" and (.upstreams // [])[0].dial == "127.0.0.1:8081")
    and any(.. | objects; .handler? == "reverse_proxy" and (.upstreams // [])[0].dial == "127.0.0.1:3000")
    and any(.apps.http.servers[]; ((.listen // []) | index(":9108") != null) and any(.. | objects; .match? == [{path: ["/health.json"]}]))
  ' vega-mail-caddy.json

  # Exercise vega-mail-health collector and success markers (zero secrets, atomic JSON).
  ${lib.getExe pkgs.python3} - \
    ${../hosts/vega/mail-health.py} \
    ${lib.escapeShellArg pkgs.runtimeShell} \
    ${
      lib.escapeShellArg (
        builtins.toJSON (
          map (n: "${n}.service") (builtins.attrNames cfg.systemd.services)
          ++ map (n: "${n}.timer") (builtins.attrNames cfg.systemd.timers)
        )
      )
    } \
    ${lib.escapeShellArg cfg.systemd.timers."acme-renew-mx.jungbl33.com".timerConfig.Unit} <<'PY'
  import json
  import os
  from pathlib import Path
  import subprocess
  import sys
  import tempfile

  script = sys.argv[1]
  runtime_shell = sys.argv[2]
  known_units = set(json.loads(sys.argv[3]))
  acme_renew_unit = sys.argv[4]

  with tempfile.TemporaryDirectory() as tmp:
      work = Path(tmp)
      stubs = work / "stubs"
      stubs.mkdir()
      state_dir = work / "health"
      repo_dir = work / "repo"
      (repo_dir / "snapshots").mkdir(parents=True)
      r2_dir = work / "r2"
      r2_dir.mkdir()
      known_units_file = work / "known-units.json"
      known_units_file.write_text(json.dumps(sorted(known_units)), encoding="utf-8")

      snap = repo_dir / "snapshots" / "4d0805dfdeadbeef"
      snap.write_text("encrypted-bytes\n")
      os.utime(snap, (1798454117, 1798454117))

      for fname in ("r2-mail-repository", "r2-mail-password", "r2-env"):
          (r2_dir / fname).write_text("TOP_SECRET_VALUE\n")

      systemctl_stub = stubs / "systemctl"
      systemctl_stub.write_text(
          f"#!{runtime_shell}\n"
          f'{sys.executable} - "$0" "{known_units_file}" "$@" <<\'EOF\'\n'
          'import json, sys\n'
          'known = set(json.loads(open(sys.argv[2], encoding="utf-8").read()))\n'
          'unit = sys.argv[-1]\n'
          'if unit not in known:\n'
          '    # Mirror real `systemctl show`: exit 0 with LoadState=not-found.\n'
          '    print("LoadState=not-found")\n'
          '    print("ActiveState=inactive")\n'
          '    print("Result=success")\n'
          '    sys.exit(0)\n'
          'print("LoadState=loaded")\n'
          'if unit.endswith(".timer"):\n'
          '    print("ActiveState=active")\n'
          '    print("LastTriggerUSec=Wed 2026-12-30 04:00:00 KST")\n'
          '    print("NextElapseUSecRealtime=Thu 2026-12-31 04:00:00 KST")\n'
          'elif unit == "restic-copy-vega-mail-to-r2.service":\n'
          '    print("ActiveState=failed")\n'
          '    print("SubState=failed")\n'
          '    print("Result=exit-code")\n'
          '    print("ConditionResult=yes")\n'
          '    print("ExecMainStatus=1")\n'
          '    print("ExecMainExitTimestamp=Wed 2026-12-30 04:00:05 KST")\n'
          'else:\n'
          '    print("ActiveState=active")\n'
          '    print("SubState=running")\n'
          '    print("Result=success")\n'
          '    print("ConditionResult=yes")\n'
          '    print("ExecMainStatus=0")\n'
          '    print("ExecMainExitTimestamp=Wed 2026-12-30 03:45:10 KST")\n'
          'EOF\n'
      )
      systemctl_stub.chmod(0o700)

      env = {**os.environ, "PATH": f"{stubs}:{os.environ['PATH']}"}
      # Leave mail-r2-copy unmarked.
      for marker in ("mail-backup", "mail-maintenance", "mail-r2-restore-drill"):
          subprocess.run(
              [sys.executable, script, "--state-dir", str(state_dir), "--mark-success", marker],
              env=env,
              check=True,
          )
      (state_dir / "mail-r2-restore-drill.json").write_text(
          json.dumps({
              "snapshot_id": "eeae42dd",
              "snapshot_time": "2026-12-31T03:45:23+09:00",
              "verified_at": "2027-01-01T04:30:10Z",
              "mailbox_count": 18,
              "email_count_sampled": 5,
              "verified_blob_bytes": 8160,
              "blob_count": 119,
              "secret_must_be_stripped": "TOP_SECRET_VALUE",
          }),
          encoding="utf-8",
      )
      (state_dir / "mail-r2-restore-drill-last-attempt.json").write_text(
          json.dumps({
              "attempted_at": "2027-01-01T04:30:10Z",
              "stage": "verify",
              "status": "ok",
              "cleanup_ok": True,
              "snapshot_id": "eeae42dd",
              "error_code": None,
              "secret_must_be_stripped": "TOP_SECRET_VALUE",
          }),
          encoding="utf-8",
      )
      subprocess.run(
          [
              sys.executable,
              script,
              "--state-dir",
              str(state_dir),
              "--mail-domain",
              "mx.jungbl33.com",
              "--repo-dir",
              str(repo_dir),
              "--r2-secrets-dir",
              str(r2_dir),
              "--disk-path",
              str(work),
          ],
          env=env,
          check=True,
      )

      raw_json = (state_dir / "health.json").read_text(encoding="utf-8")
      assert "TOP_SECRET_VALUE" not in raw_json, raw_json
      data = json.loads(raw_json)
      assert data["schema_version"] == 1
      assert data["r2_configured"] is True
      assert data["local_mail_repo"]["snapshot_count"] == 1
      assert data["local_mail_repo"]["latest_snapshot_at"] is not None
      assert data["markers"]["mail_backup_last_success"] is not None
      assert data["markers"]["mail_maintenance_last_success"] is not None
      assert data["markers"]["mail_r2_copy_last_success"] is None
      assert data["markers"]["mail_r2_restore_drill_last_success"] is not None
      assert data["r2_restore_drill"]["snapshot_id"] == "eeae42dd"
      assert data["r2_restore_drill"]["verified_blob_bytes"] == 8160
      assert "secret_must_be_stripped" not in data["r2_restore_drill"]
      assert data["r2_restore_drill_last_attempt"]["status"] == "ok"
      assert data["r2_restore_drill_last_attempt"]["cleanup_ok"] is True
      assert "secret_must_be_stripped" not in data["r2_restore_drill_last_attempt"]
      assert all("error" not in entry and entry.get("load_state") == "loaded" for entry in data["units"].values()), data["units"]
      assert all("error" not in entry and entry.get("load_state") == "loaded" for entry in data["timers"].values()), data["timers"]
      assert acme_renew_unit in data["units"], (acme_renew_unit, data["units"])
      assert data["units"][acme_renew_unit]["result"] == "success"

      # Negative test: a nonexistent ACME unit must surface an explicit error
      # even when `systemctl show` exits 0 with LoadState=not-found.
      subprocess.run(
          [
              sys.executable,
              script,
              "--state-dir",
              str(state_dir),
              "--mail-domain",
              "mx.jungbl33.com",
              "--acme-renew-unit",
              "acme-nonexistent.service",
              "--repo-dir",
              str(repo_dir),
              "--r2-secrets-dir",
              str(r2_dir),
              "--disk-path",
              str(work),
          ],
          env=env,
          check=True,
      )
      missing_data = json.loads((state_dir / "health.json").read_text(encoding="utf-8"))
      assert missing_data["units"]["acme-nonexistent.service"]["load_state"] == "not-found"
      assert "error" in missing_data["units"]["acme-nonexistent.service"]
      assert data["units"]["restic-backups-vega-mail.service"]["result"] == "success"
      assert data["units"]["restic-backups-vega-mail-maintenance.service"]["result"] == "success"
      assert data["units"]["restic-copy-vega-mail-to-r2.service"]["result"] == "exit-code"
      assert data["units"]["restic-copy-vega-mail-to-r2.service"]["exec_main_status"] == 1
      assert data["units"]["vega-mail-r2-restore-drill-fetch.service"]["result"] == "success"
      assert data["units"]["vega-mail-r2-restore-drill-verify.service"]["result"] == "success"
      assert data["timers"]["restic-copy-vega-mail-to-r2.timer"]["active_state"] == "active"
      assert data["timers"]["restic-backups-vega-mail-maintenance.timer"]["active_state"] == "active"
      assert data["timers"]["vega-mail-r2-restore-drill.timer"]["active_state"] == "active"
      assert data["timers"]["acme-renew-mx.jungbl33.com.timer"]["active_state"] == "active"
      assert str(work) in data["disks"] and data["disks"][str(work)]["total_bytes"] > 0
  PY

  # Exercise vega-mail-restore-drill end-to-end against real Stalwart 1.x and restic
  # inside the network-isolated Nix sandbox: seed DB+FileSystem BlobStore+route+email,
  # back up to restic, delete origin, restore, sanitize routes/listeners, and read RFC822 over JMAP.
  SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt \
  ${lib.getExe pkgs.python3} - \
    ${../hosts/vega/mail-restore-drill.py} \
    ${lib.escapeShellArg (lib.getExe pkgs.stalwart_1)} \
    ${lib.escapeShellArg (lib.getExe pkgs.restic)} <<'PY'
  import base64
  import json
  import os
  from pathlib import Path
  import shutil
  import socket
  import subprocess
  import sys
  import tempfile
  import time
  import urllib.request

  drill_script, stalwart_bin, restic_bin = sys.argv[1:]

  def free_port() -> int:
      with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
          s.bind(("127.0.0.1", 0))
          return s.getsockname()[1]

  def wait_live(proc, base_url):
      deadline = time.monotonic() + 45.0
      while time.monotonic() < deadline:
          if proc.poll() is not None:
              out = proc.stdout.read().decode("utf-8", "replace")
              raise AssertionError(f"seed stalwart exited {proc.returncode}:\n{out[-2000:]}")
          try:
              with urllib.request.urlopen(f"{base_url}/healthz/live", timeout=1.0) as r:
                  if r.status == 200:
                      return
          except Exception:
              time.sleep(0.25)
      raise AssertionError("seed stalwart timed out")

  def jmap(url, auth, using, calls):
      req = urllib.request.Request(
          url,
          data=json.dumps({"using": using, "methodCalls": calls}).encode(),
          headers={"Authorization": auth, "Content-Type": "application/json"},
      )
      with urllib.request.urlopen(req, timeout=20) as r:
          data = json.load(r)
      for name, payload, cid in data["methodResponses"]:
          assert name != "error", (cid, payload)
      return {cid: payload for _, payload, cid in data["methodResponses"]}

  with tempfile.TemporaryDirectory(prefix="vega-mail-drill-test-") as tmp:
      root = Path(tmp)
      seed_root = root / "seed"
      seed_db = seed_root / "var/lib/stalwart/db"
      # Keep BlobStore path matching the restored read-only path used during verify.
      work_dir = root / "work"
      restored_blobs_path = work_dir / "restore/srv/stalwart/blobs"
      seed_blobs = seed_root / "srv/stalwart/blobs"
      seed_db.mkdir(parents=True)
      seed_blobs.mkdir(parents=True)

      # Point BlobStore to the exact path that verify will expose read-only.
      # For seeding we temporarily use a symlink at restored_blobs_path -> seed_blobs,
      # then remove it before restic restore so the restored files truly come from restic.
      restored_blobs_path.parent.mkdir(parents=True)
      restored_blobs_path.symlink_to(seed_blobs)

      seed_cfg = root / "seed-stalwart.json"
      seed_cfg.write_text(json.dumps({"@type": "RocksDb", "path": str(seed_db)}), encoding="utf-8")
      port = free_port()
      base_url = f"http://127.0.0.1:{port}"
      admin_pw = "seed-admin-secret-123"
      admin_auth = "Basic " + base64.b64encode(f"admin:{admin_pw}".encode()).decode()

      env_rec = {
          **os.environ,
          "STALWART_PUBLIC_URL": base_url,
          "STALWART_RECOVERY_ADMIN": f"admin:{admin_pw}",
          "STALWART_RECOVERY_MODE": "true",
          "STALWART_RECOVERY_MODE_BIND": "127.0.0.1",
          "STALWART_RECOVERY_MODE_PORT": str(port),
      }
      proc = subprocess.Popen(
          [stalwart_bin, f"--config={seed_cfg}"],
          env=env_rec,
          stdout=subprocess.PIPE,
          stderr=subprocess.STDOUT,
      )
      try:
          wait_live(proc, base_url)
          mgmt = ["urn:ietf:params:jmap:core", "urn:stalwart:jmap"]
          r1 = jmap(f"{base_url}/jmap", admin_auth, mgmt, [
              ["x:BlobStore/set", {"accountId": "sys", "update": {"singleton": {"@type": "FileSystem", "path": str(restored_blobs_path), "depth": 2}}}, "bs"],
              ["x:NetworkListener/set", {"accountId": "sys", "create": {
                  "http": {"name": "http", "protocol": "http", "bind": {f"127.0.0.1:{port}": True}, "implicitTls": False},
                  "smtp": {"name": "smtp", "protocol": "smtp", "bind": {"127.0.0.1:2525": True}, "implicitTls": False},
              }}, "nl"],
              ["x:MtaRoute/set", {"accountId": "sys", "create": {
                  "relay": {"@type": "Relay", "name": "smtp2go", "host": "127.0.0.1", "port": 2526, "protocol": "smtp", "implicitTls": False},
              }}, "rt"],
              ["x:Domain/set", {"accountId": "sys", "create": {"d0": {"name": "jungbl33.com"}}}, "dom"],
          ])
          dom_id = r1["dom"]["created"]["d0"]["id"]
          r2 = jmap(f"{base_url}/jmap", admin_auth, mgmt, [
              ["x:Account/set", {"accountId": "sys", "create": {"u0": {"@type": "User", "name": "me", "domainId": dom_id}}}, "acc"],
          ])
          acct_id = r2["acc"]["created"]["u0"]["id"]
          r3 = jmap(f"{base_url}/jmap", admin_auth, mgmt, [
              ["x:ApiKey/set", {"accountId": acct_id, "create": {"k0": {
                  "description": "seed import",
                  "permissions": {"@type": "Replace", "permissions": {
                      "authenticate": True,
                      "jmapMailboxGet": True,
                      "jmapMailboxCreate": True,
                      "jmapEmailImport": True,
                      "jmapEmailGet": True,
                      "jmapEmailQuery": True,
                  }},
                  "allowedIps": {},
              }}}, "key"],
          ])
          seed_token = r3["key"]["created"]["k0"]["secret"]
      finally:
          proc.terminate()
          proc.wait(timeout=15)

      # Boot normal mode briefly to import one genuine RFC822 message into RocksDB + FileSystem BlobStore.
      env_norm = {
          **os.environ,
          "STALWART_PUBLIC_URL": base_url,
          "STALWART_RECOVERY_ADMIN": f"admin:{admin_pw}",
      }
      proc2 = subprocess.Popen(
          [stalwart_bin, f"--config={seed_cfg}"],
          env=env_norm,
          stdout=subprocess.PIPE,
          stderr=subprocess.STDOUT,
      )
      raw_rfc822 = (
          b"From: Intra 42 <no-reply@42.fr>\r\n"
          b"To: me@jungbl33.com\r\n"
          b"Subject: Restore Drill Verification Mail\r\n"
          b"Date: Wed, 30 Dec 2026 15:00:59 +0000\r\n"
          b"Message-ID: <drill-test@42.fr>\r\n"
          b"\r\n"
          b"Verified restore payload from restic.\r\n"
      )
      try:
          wait_live(proc2, base_url)
          bearer = f"Bearer {seed_token}"
          with urllib.request.urlopen(urllib.request.Request(f"{base_url}/jmap/session", headers={"Authorization": bearer}), timeout=10) as r:
              sess = json.load(r)
          mail_acct = sess["primaryAccounts"]["urn:ietf:params:jmap:mail"]
          upload_url = sess["uploadUrl"].replace("{accountId}", mail_acct)
          up_req = urllib.request.Request(
              upload_url,
              data=raw_rfc822,
              headers={"Authorization": bearer, "Content-Type": "message/rfc822"},
          )
          with urllib.request.urlopen(up_req, timeout=10) as r:
              blob_id = json.load(r)["blobId"]
          mail_using = ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"]
          mres = jmap(sess["apiUrl"], bearer, mail_using, [
              ["Mailbox/get", {"accountId": mail_acct}, "mg"],
          ])
          mboxes = mres["mg"]["list"]
          if mboxes:
              inbox_id = mboxes[0]["id"]
          else:
              cres = jmap(sess["apiUrl"], bearer, mail_using, [
                  ["Mailbox/set", {"accountId": mail_acct, "create": {"ib": {"name": "Inbox", "role": "inbox"}}}, "mc"],
              ])
              inbox_id = cres["mc"]["created"]["ib"]["id"]
          jmap(sess["apiUrl"], bearer, mail_using, [
              ["Email/import", {"accountId": mail_acct, "emails": {"e0": {"blobId": blob_id, "mailboxIds": {inbox_id: True}}}}, "imp"],
          ])
      finally:
          proc2.terminate()
          proc2.wait(timeout=15)

      # Back up seeded DB + blobs into a real restic repo with the exact archive layout (/var/lib/stalwart/db, /srv/stalwart/blobs).
      repo_dir = root / "restic-repo"
      pw_file = root / "repo-pw"
      repo_file = root / "repo-url"
      pw_file.write_text("drill-test-restic-passphrase\n", encoding="utf-8")
      repo_file.write_text(f"{repo_dir}\n", encoding="utf-8")
      restic_env = {**os.environ, "PATH": f"{Path(restic_bin).parent}:{os.environ['PATH']}"}
      subprocess.run([restic_bin, "--no-cache", "-r", str(repo_dir), "--password-file", str(pw_file), "init"], env=restic_env, check=True)
      # Run backup from seed_root using relative paths so restored layout is var/lib/stalwart/db and srv/stalwart/blobs.
      subprocess.run(
          [restic_bin, "--no-cache", "-r", str(repo_dir), "--password-file", str(pw_file), "backup", "var/lib/stalwart/db", "srv/stalwart/blobs"],
          cwd=seed_root,
          env=restic_env,
          check=True,
      )

      # Destroy origin completely so restore can only come from restic!
      shutil.rmtree(seed_root)
      shutil.rmtree(work_dir)

      health_dir = root / "health"
      empty_resolv = root / "empty-resolv.conf"
      empty_resolv.write_text("", encoding="utf-8")
      non_empty_resolv = root / "non-empty-resolv.conf"
      non_empty_resolv.write_text("nameserver 1.1.1.1\n", encoding="utf-8")

      # Negative test 1: strict R2 endpoint regex rejects arbitrary HTTPS S3 URLs and records failure.
      evil_repo_file = root / "evil-repo-url"
      evil_repo_file.write_text("s3:https://evil.example.com/bucket/vega-mail\n", encoding="utf-8")
      bad_url = subprocess.run(
          [sys.executable, drill_script, "fetch", "--work-dir", str(work_dir), "--health-dir", str(health_dir), "--repo-file", str(evil_repo_file), "--password-file", str(pw_file)],
          env=restic_env,
          capture_output=True,
          text=True,
      )
      assert bad_url.returncode != 0 and "invalid_repo_url" in bad_url.stderr, bad_url.stderr
      attempt1 = json.loads((health_dir / "mail-r2-restore-drill-last-attempt.json").read_text(encoding="utf-8"))
      assert attempt1["stage"] == "fetch" and attempt1["status"] == "failed" and attempt1["error_code"] == "invalid_repo_url" and attempt1["cleanup_ok"] is True

      # Negative test 2: non-empty masked path triggers sandbox breach failure.
      non_empty_mask = root / "non-empty-mask"
      non_empty_mask.mkdir()
      (non_empty_mask / "leak").write_text("x", encoding="utf-8")
      bad_mask = subprocess.run(
          [sys.executable, drill_script, "fetch", "--work-dir", str(work_dir), "--health-dir", str(health_dir), "--repo-file", str(repo_file), "--password-file", str(pw_file), "--repo-url-regex", "^/", "--min-free-bytes", "0", "--masked-path", str(non_empty_mask)],
          env=restic_env,
          capture_output=True,
          text=True,
      )
      assert bad_mask.returncode != 0 and "sandbox_masked_path_nonempty" in bad_mask.stderr, bad_mask.stderr

      # Negative test 3: restore budget cap rejects oversize restore before writing plaintext.
      empty_mask = root / "empty-mask"
      empty_mask.mkdir()
      bad_budget = subprocess.run(
          [sys.executable, drill_script, "fetch", "--work-dir", str(work_dir), "--health-dir", str(health_dir), "--repo-file", str(repo_file), "--password-file", str(pw_file), "--repo-url-regex", "^/", "--max-restore-bytes", "1", "--min-free-bytes", "0", "--owner", "", "--masked-path", str(empty_mask)],
          env=restic_env,
          capture_output=True,
          text=True,
      )
      assert bad_budget.returncode != 0 and "restore_exceeds_budget" in bad_budget.stderr, bad_budget.stderr
      assert not (work_dir / "restore").exists()

      # Negative test 4: verify rejects non-empty resolv.conf and cleans up restored plaintext.
      subprocess.run(
          [sys.executable, drill_script, "fetch", "--work-dir", str(work_dir), "--health-dir", str(health_dir), "--repo-file", str(repo_file), "--password-file", str(pw_file), "--repo-url-regex", "^/", "--min-free-bytes", "0", "--owner", "", "--masked-path", str(empty_mask)],
          env=restic_env,
          check=True,
      )
      bad_dns = subprocess.run(
          [
              sys.executable, drill_script, "verify",
              "--work-dir", str(work_dir), "--health-dir", str(health_dir),
              "--blobs-mount-path", str(restored_blobs_path),
              "--resolv-conf-path", str(non_empty_resolv),
              "--stalwart-bin", stalwart_bin, "--stalwart-user", "",
              "--masked-path", str(empty_mask),
          ],
          env=restic_env,
          capture_output=True,
          text=True,
      )
      assert bad_dns.returncode != 0 and "dns_sandbox_breach" in bad_dns.stderr, bad_dns.stderr
      assert not (work_dir / "restore").exists(), "failed verify must clean up restored plaintext"
      attempt_dns = json.loads((health_dir / "mail-r2-restore-drill-last-attempt.json").read_text(encoding="utf-8"))
      assert attempt_dns["stage"] == "verify" and attempt_dns["status"] == "failed" and attempt_dns["cleanup_ok"] is True

      # Positive fetch + read-only blob lock + real Stalwart 1.4.0 verify + verified cleanup!
      subprocess.run(
          [sys.executable, drill_script, "fetch", "--work-dir", str(work_dir), "--health-dir", str(health_dir), "--repo-file", str(repo_file), "--password-file", str(pw_file), "--repo-url-regex", "^/", "--min-free-bytes", "0", "--owner", "", "--masked-path", str(empty_mask)],
          env=restic_env,
          check=True,
      )

      # Make restored blobs read-only to exercise verify's RO check.
      for dirpath, dirnames, filenames in os.walk(restored_blobs_path, topdown=False):
          for fname in filenames:
              os.chmod(os.path.join(dirpath, fname), 0o444)
          os.chmod(dirpath, 0o555)

      verify_port = free_port()
      subprocess.run(
          [
              sys.executable,
              drill_script,
              "verify",
              "--work-dir",
              str(work_dir),
              "--health-dir",
              str(health_dir),
              "--blobs-mount-path",
              str(restored_blobs_path),
              "--resolv-conf-path",
              str(empty_resolv),
              "--account-email",
              "me@jungbl33.com",
              "--port",
              str(verify_port),
              "--stalwart-bin",
              stalwart_bin,
              "--stalwart-user",
              "",
              "--masked-path",
              str(empty_mask),
          ],
          env=restic_env,
          check=True,
      )

      # Verify plaintext artifacts were completely removed before success was recorded.
      assert not (work_dir / "restore").exists(), "verify must remove restored plaintext before exiting 0"
      assert not (work_dir / "stalwart.json").exists()
      assert not (work_dir / "snapshot.json").exists()

      summary_text = (health_dir / "mail-r2-restore-drill.json").read_text(encoding="utf-8")
      assert "Restore Drill Verification Mail" not in summary_text
      assert "seed-admin-secret" not in summary_text
      summary = json.loads(summary_text)
      assert summary["mailbox_count"] >= 1, summary
      assert summary["email_count_sampled"] == 1, summary
      assert summary["verified_blob_bytes"] == len(raw_rfc822), summary
      assert summary["blob_count"] >= 1, summary
      assert summary["snapshot_id"], summary
      attempt_ok = json.loads((health_dir / "mail-r2-restore-drill-last-attempt.json").read_text(encoding="utf-8"))
      assert attempt_ok["status"] == "ok" and attempt_ok["cleanup_ok"] is True and attempt_ok["error_code"] is None
  PY

  # Exercise vega-morning-build orchestration, cache-split grimoire offload, and fallbacks.
  ${lib.getExe pkgs.python3} - \
    ${../hosts/vega/morning-build.py} \
    ${lib.escapeShellArg pkgs.runtimeShell} <<'PY'
  import json
  import os
  from pathlib import Path
  import shlex
  import subprocess
  import sys
  import tempfile

  script = sys.argv[1]
  runtime_shell = sys.argv[2]

  with tempfile.TemporaryDirectory() as tmp:
      work = Path(tmp)
      stubs = work / "stubs"
      stubs.mkdir()
      log_file = work / "events.jsonl"

      git_stub = stubs / "git"
      git_stub.write_text(
          f"#!{runtime_shell}\n"
          f'{sys.executable} - "$0" "$@" <<\'EOF\'\n'
          'import json, os, pathlib, sys\n'
          'argv = sys.argv[2:]\n'
          'with open(os.environ["VMB_LOG"], "a") as fh:\n'
          '    fh.write(json.dumps({"cmd": "git", "argv": argv}) + "\\n")\n'
          'if argv[0] == "clone":\n'
          '    repo = pathlib.Path(argv[-1])\n'
          '    (repo / ".git").mkdir(parents=True, exist_ok=True)\n'
          'elif len(argv) >= 4 and argv[2] == "rev-parse":\n'
          '    print(os.environ.get("VMB_COMMIT", "deadbeef1234567890"))\n'
          'EOF\n'
      )
      git_stub.chmod(0o700)

      ssh_stub = stubs / "ssh"
      ssh_stub.write_text(
          f"#!{runtime_shell}\n"
          f'{sys.executable} - "$0" "$@" <<\'EOF\'\n'
          'import json, os, pathlib, subprocess, sys\n'
          'argv = sys.argv[2:]\n'
          'with open(os.environ["VMB_LOG"], "a") as fh:\n'
          '    fh.write(json.dumps({"cmd": "ssh", "argv": argv}) + "\\n")\n'
          'if "-M" in argv:\n'
          '    sys.exit(int(os.environ.get("VMB_SSH_OPEN_RC", "0")))\n'
          'if "-O" in argv:\n'
          '    sys.exit(0)\n'
          'if argv and "nix-store --delete" in argv[-1]:\n'
          '    rc = int(os.environ.get("VMB_DELETE_RC", "0"))\n'
          '    if rc != 0:\n'
          '        sys.exit(rc)\n'
          '    print("4 store paths deleted, 100.00 MiB freed")\n'
          '    sys.exit(0)\n'
          'if argv and "current-generation" in argv[-1]:\n'
          '    # Execute morning-build.py\'s actual probe command against a real\n'
          '    # temporary standalone Hjem directory tree.\n'
          '    fake_home = pathlib.Path(os.environ["VMB_REMOTE_HOME"])\n'
          '    env = {**os.environ, "HOME": str(fake_home)}\n'
          '    env.pop("XDG_STATE_HOME", None)\n'
          '    p = subprocess.run([os.environ["VMB_SH"], "-c", argv[-1]], env=env, text=True, capture_output=True)\n'
          '    sys.stdout.write(p.stdout)\n'
          '    sys.stderr.write(p.stderr)\n'
          '    sys.exit(p.returncode)\n'
          'if argv and "expire-generations" in argv[-1]:\n'
          '    rc = int(os.environ.get("VMB_GRIMOIRE_HJEM_RC", "0"))\n'
          '    if rc != 0:\n'
          '        sys.exit(rc)\n'
          '    if os.environ.get("VMB_SKIP_POST_STATE") != "1":\n'
          '        state_dir = pathlib.Path(os.environ["VMB_REMOTE_HOME"]) / ".local/state/hjem/standalone"\n'
          '        gen_id = "generation-1798768999-1"\n'
          '        gen_dir = state_dir / "generations" / gen_id\n'
          '        (gen_dir / "gc-roots").mkdir(parents=True, exist_ok=True)\n'
          '        (gen_dir / "profile-1-link").mkdir(parents=True, exist_ok=True)\n'
          '        prof = gen_dir / "profile"\n'
          '        if prof.exists() or prof.is_symlink():\n'
          '            prof.unlink()\n'
          '        prof.symlink_to(gen_dir / "profile-1-link")\n'
          '        desired = json.loads(os.environ.get("VMB_GRIMOIRE_NEW_HJEM", \'{"manifest":{"version":3,"files":[{"clobber":false,"source":"/nix/store/new-bashrc","target":"/home/jungblee/.bashrc","type":"symlink"},{"clobber":false,"source":"/nix/store/new-profile","target":"/home/jungblee/.profile","type":"symlink"}]},"packages":["/nix/store/new-pkg-b","/nix/store/new-pkg-a"]}\'))\n'
          '        (state_dir / "current").mkdir(parents=True, exist_ok=True)\n'
          '        m_bytes = json.dumps(desired["manifest"], indent=2)\n'
          '        (state_dir / "current/manifest.json").write_text(m_bytes)\n'
          '        (gen_dir / "manifest.json").write_text(m_bytes)\n'
          '        (gen_dir / "packages.json").write_text(json.dumps(desired["packages"]))\n'
          '        cur_prof = state_dir / "current-profile"\n'
          '        if cur_prof.exists() or cur_prof.is_symlink():\n'
          '            cur_prof.unlink()\n'
          '        cur_prof.symlink_to(prof)\n'
          '        (state_dir / "current-generation").write_text(gen_id + "\\n")\n'
          '    sys.exit(0)\n'
          'if argv and "for p in " in argv[-1] and "[ -e " in argv[-1]:\n'
          '    if os.environ.get("VMB_REMOTE_PARTIAL_OUT"):\n'
          '        print(os.environ["VMB_REMOTE_PARTIAL_OUT"])\n'
          '    sys.exit(0)\n'
          'if int(os.environ.get("VMB_REMOTE_RC", "0")) != 0:\n'
          '    sys.exit(int(os.environ["VMB_REMOTE_RC"]))\n'
          'print("/nix/store/out-niri")\n'
          'print("/nix/store/out-aerc")\n'
          'EOF\n'
      )
      ssh_stub.chmod(0o700)

      nix_stub = stubs / "nix"
      nix_stub.write_text(
          f"#!{runtime_shell}\n"
          f'{sys.executable} - "$0" "$@" <<\'EOF\'\n'
          'import json, os, pathlib, sys\n'
          'argv = sys.argv[2:]\n'
          'with open(os.environ["VMB_LOG"], "a") as fh:\n'
          '    fh.write(json.dumps({"cmd": "nix", "argv": argv, "sshopts": os.environ.get("NIX_SSHOPTS", "")}) + "\\n")\n'
          'if argv[:2] == ["eval", "--json"] and "hjemConfigurations" in argv[-1]:\n'
          '    print(os.environ.get("VMB_GRIMOIRE_NEW_HJEM", \'{"manifest":{"version":3,"files":[{"clobber":false,"source":"/nix/store/new-bashrc","target":"/home/jungblee/.bashrc","type":"symlink"},{"clobber":false,"source":"/nix/store/new-profile","target":"/home/jungblee/.profile","type":"symlink"}]},"packages":["/nix/store/new-pkg-b","/nix/store/new-pkg-a"]}\'))\n'
          'elif argv[:2] == ["eval", "--json"]:\n'
          '    print(json.dumps(["orion", "torvalds"]))\n'
          'elif argv[0] == "build" and "--dry-run" in argv and "--json" in argv:\n'
          '    target = argv[-1]\n'
          '    if "torvalds" in target:\n'
          '        sys.stderr.write(\n'
          '            "these 5 derivations will be built:\\n"\n'
          '            "  /nix/store/111-niri.drv\\n"\n'
          '            "  /nix/store/222-aerc.drv\\n"\n'
          '            "  /nix/store/333-needs-noctalia.drv\\n"\n'
          '            "  /nix/store/444-etc.drv\\n"\n'
          '            "  /nix/store/555-src.drv\\n"\n'
          '            "these 1 paths will be fetched:\\n"\n'
          '            "  /nix/store/zzz-noctalia\\n"\n'
          '        )\n'
          '        print(json.dumps([{"drvPath": "/nix/store/444-etc.drv", "outputs": {"out": "/nix/store/out-torvalds"}}]))\n'
          '    else:\n'
          '        print(json.dumps([{"drvPath": "/nix/store/000-orion.drv", "outputs": {"out": "/nix/store/out-orion"}}]))\n'
          'elif argv[0] == "derivation" and argv[1] == "show":\n'
          '    print(json.dumps({\n'
          '        "version": 4,\n'
          '        "derivations": {\n'
          '            "111-niri.drv": {"outputs": {"out": {"path": "out-niri"}}, "env": {"stdenv": "/nix/store/stdenv", "name": "niri"}},\n'
          '            "222-aerc.drv": {"outputs": {"out": {"path": "/nix/store/out-aerc"}}, "env": {"out": "/nix/store/out-aerc"}, "structuredAttrs": {"stdenv": "/nix/store/stdenv", "name": "aerc"}},\n'
          '            "333-needs-noctalia.drv": {"outputs": {"out": {}}, "env": {"stdenv": "/nix/store/stdenv", "name": "needs-noctalia"}},\n'
          '            "444-etc.drv": {"outputs": {"out": {}}, "env": {"stdenv": "/nix/store/stdenv", "preferLocalBuild": "1", "buildCommand": "true"}},\n'
          '            "555-src.drv": {"outputs": {"out": {"hash": "abc"}}, "env": {"stdenv": "/nix/store/stdenv"}},\n'
          '        },\n'
          '    }))\n'
          'elif argv[0] == "build" and "--dry-run" in argv and "https://cache.nixos.org" in argv:\n'
          '    target = argv[-1]\n'
          '    if "333-needs-noctalia.drv" in target:\n'
          '        sys.stderr.write(\n'
          '            "these 2 derivations will be built:\\n"\n'
          '            "  /nix/store/333-needs-noctalia.drv\\n"\n'
          '            "  /nix/store/999-quickshell-from-noctalia.drv\\n"\n'
          '        )\n'
          '    else:\n'
          '        sys.stderr.write(f"these 1 derivations will be built:\\n  {target.split(\x27^\x27)[0]}\\n")\n'
          'elif argv[0] == "copy" and "--no-check-sigs" in argv:\n'
          '    if int(os.environ.get("VMB_COPY_BACK_RC", "0")) != 0:\n'
          '        sys.exit(int(os.environ["VMB_COPY_BACK_RC"]))\n'
          'elif argv[0] == "build" and "--out-link" in argv:\n'
          '    if os.environ.get("VMB_FAIL_HOST") and os.environ["VMB_FAIL_HOST"] in argv[-1]:\n'
          '        sys.exit(1)\n'
          '    out_link = pathlib.Path(argv[argv.index("--out-link") + 1])\n'
          '    out_link.symlink_to("/nix/store/out-built")\n'
          'EOF\n'
      )
      nix_stub.chmod(0o700)

      attic_stub = stubs / "attic"
      attic_stub.write_text(
          f"#!{runtime_shell}\n"
          f'{sys.executable} - "$0" "$@" <<\'EOF\'\n'
          'import json, os, pathlib, subprocess, sys\n'
          'with open(os.environ["VMB_LOG"], "a") as fh:\n'
          '    fh.write(json.dumps({"cmd": "attic", "argv": sys.argv[2:]}) + "\\n")\n'
          'EOF\n'
      )
      attic_stub.chmod(0o700)

      def seed_remote_hjem(
          remote_home: Path,
          *,
          gen_id: str = "generation-1798768000-1",
          live_manifest: dict | None = None,
          gen_manifest: dict | None = None,
          packages: list[str] | None = None,
          wrong_profile_target: bool = False,
      ) -> None:
          default_m = {
              "version": 3,
              "files": [
                  {
                      "target": "/home/jungblee/.bashrc",
                      "source": "/nix/store/old-bashrc",
                      "type": "symlink",
                      "clobber": False,
                  }
              ],
          }
          lm = live_manifest if live_manifest is not None else default_m
          gm = gen_manifest if gen_manifest is not None else lm
          pkgs = packages if packages is not None else ["/nix/store/old-pkg"]
          state_dir = remote_home / ".local/state/hjem/standalone"
          gen_dir = state_dir / "generations" / gen_id
          (gen_dir / "gc-roots").mkdir(parents=True, exist_ok=True)
          (gen_dir / "profile-1-link").mkdir(parents=True, exist_ok=True)
          prof = gen_dir / "profile"
          if prof.exists() or prof.is_symlink():
              prof.unlink()
          prof.symlink_to(gen_dir / "profile-1-link")
          (state_dir / "current").mkdir(parents=True, exist_ok=True)
          (state_dir / "current/manifest.json").write_text(json.dumps(lm, indent=2))
          (gen_dir / "manifest.json").write_text(json.dumps(gm, indent=2))
          (gen_dir / "packages.json").write_text(json.dumps(pkgs))
          cur_prof = state_dir / "current-profile"
          if cur_prof.exists() or cur_prof.is_symlink():
              cur_prof.unlink()
          if wrong_profile_target:
              other = state_dir / "other-profile"
              other.mkdir(parents=True, exist_ok=True)
              cur_prof.symlink_to(other)
          else:
              cur_prof.symlink_to(prof)
          (state_dir / "current-generation").write_text(gen_id + "\n")

      def run_case(name, extra_args=None, extra_env=None, state=None, seed_kwargs=None):
          log_file.unlink(missing_ok=True)
          st = state or (work / f"state-{name}")
          st.mkdir(parents=True, exist_ok=True)
          remote_home = st / "remote-home"
          if not remote_home.exists():
              seed_remote_hjem(remote_home, **(seed_kwargs or {}))
          key = st / "grimoire_ed25519"
          if not key.exists():
              key.write_text("dummy-key\n")
          (st / "cache-pubkey").write_text("nixconf:TESTKEY==\n")
          env = {
              **os.environ,
              "HOME": str(st / "home"),
              "VMB_REMOTE_HOME": str(remote_home),
              "VMB_SH": runtime_shell,
              "PATH": f"{stubs}:{os.environ['PATH']}",
              "VMB_LOG": str(log_file),
              **(extra_env or {}),
          }
          cmd = [
              sys.executable, script,
              "--state-dir", str(st),
              "--grimoire-key", str(key),
              *(extra_args or []),
          ]
          res = subprocess.run(cmd, env=env, text=True, capture_output=True, timeout=15)
          events = [json.loads(line) for line in log_file.read_text().splitlines()] if log_file.exists() else []
          return res, events, st

      # 1. Cache-split offload: ONLY niri & aerc go to grimoire (not preferLocalBuild, FOD,
      #    or needs-noctalia which would pull uncached quickshell); UDSRemoteStore enforces cores/jobs;
      #    Attic push + GC + commit marker succeed.
      res, events, st = run_case("split")
      assert res.returncode == 0, (res.stderr, events)
      uploads = [e for e in events if e["cmd"] == "nix" and e["argv"][:2] == ["copy", "--derivation"]]
      assert len(uploads) == 1, uploads
      assert uploads[0]["argv"][4:] == ["/nix/store/111-niri.drv", "/nix/store/222-aerc.drv"], uploads
      assert "ForwardAgent=no" in uploads[0]["sshopts"], uploads[0]
      remote_builds = [
          e for e in events
          if e["cmd"] == "ssh"
          and "-M" not in e["argv"]
          and "-O" not in e["argv"]
          and "nix-store --delete" not in e["argv"][-1]
          and "current-generation" not in e["argv"][-1]
          and "expire-generations" not in e["argv"][-1]
      ]
      assert len(remote_builds) == 1, remote_builds
      remote_cmd = shlex.split(remote_builds[0]["argv"][-1])
      assert remote_cmd == [
          "nix", "--extra-experimental-features", "nix-command", "build",
          "--no-link", "--print-out-paths", "--cores", "12", "--max-jobs", "4", "--keep-going",
          "/nix/store/111-niri.drv^*", "/nix/store/222-aerc.drv^*",
      ], remote_cmd
      hjem_switches = [e for e in events if e["cmd"] == "ssh" and "expire-generations" in e["argv"][-1]]
      assert len(hjem_switches) == 1, hjem_switches
      hjem_cmd = hjem_switches[0]["argv"][-1]
      assert "accept-flake-config = false" in hjem_cmd, hjem_cmd
      assert "extra-experimental-features = nix-command flakes" in hjem_cmd, hjem_cmd
      assert "'git+https://github.com/jungbl33/nixconf.git?ref=push-mlnyurqqulwu&rev=deadbeef1234567890#packages.x86_64-linux.hjem'" in hjem_cmd, hjem_cmd
      assert "'git+https://github.com/jungbl33/nixconf.git?ref=push-mlnyurqqulwu&rev=deadbeef1234567890#packages.x86_64-linux.grimoire-hjem'" in hjem_cmd, hjem_cmd
      assert 'standalone switch --store-path "$cfg"' in hjem_cmd, hjem_cmd
      assert "standalone expire-generations --keep-last 5" in hjem_cmd and "nix store gc" not in hjem_cmd, hjem_cmd
      # Probe runs both before switch and after switch to verify committed consistency.
      hjem_probes = [e for e in events if e["cmd"] == "ssh" and "current-generation" in e["argv"][-1]]
      assert len(hjem_probes) == 2, hjem_probes
      remote_deletes = [e for e in events if e["cmd"] == "ssh" and "nix-store --delete" in e["argv"][-1]]
      assert len(remote_deletes) == 1, remote_deletes
      delete_cmd = remote_deletes[0]["argv"][-1]
      for expected_path in ("/nix/store/111-niri.drv", "/nix/store/222-aerc.drv", "/nix/store/out-niri", "/nix/store/out-aerc"):
          assert expected_path in delete_cmd, delete_cmd
      assert delete_cmd.index("/nix/store/out-niri") < delete_cmd.index("/nix/store/111-niri.drv"), delete_cmd
      copies_back = [e for e in events if e["cmd"] == "nix" and e["argv"][:3] == ["copy", "--no-check-sigs", "--substitute-on-destination"]]
      assert len(copies_back) == 1, copies_back
      pushes = [e for e in events if e["cmd"] == "attic" and e["argv"][:2] == ["push", "vega:nixconf"]]
      assert len(pushes) == 2, pushes
      gcs = [e for e in events if e["cmd"] == "nix" and e["argv"] == ["store", "gc"]]
      assert len(gcs) == 1, gcs
      assert (st / "last-built-commit").read_text().strip() == "deadbeef1234567890"
      assert (st / "last-grimoire-home-commit").read_text().strip() == "deadbeef1234567890"

      # 2. Re-running on same commit skips builds and grimoire home sync cleanly.
      res, events, _ = run_case("skip", state=st)
      assert res.returncode == 0, res.stderr
      assert not any(e["cmd"] in ("nix", "attic", "ssh") for e in events), events

      # 3. Semantically identical consistent grimoire Hjem generation (different
      #    key/list ordering) skips remote switch while recording marker.
      same_manifest = {
          "version": 3,
          "files": [
              {"type": "symlink", "target": "/home/jungblee/.profile", "source": "/nix/store/new-profile", "clobber": False},
              {"type": "symlink", "target": "/home/jungblee/.bashrc", "source": "/nix/store/new-bashrc", "clobber": False},
          ],
      }
      same_pkgs = ["/nix/store/new-pkg-a", "/nix/store/new-pkg-b"]
      res, events, st_same = run_case(
          "same-home",
          seed_kwargs={"live_manifest": same_manifest, "packages": same_pkgs},
      )
      assert res.returncode == 0, res.stderr
      assert not any(e["cmd"] == "ssh" and "expire-generations" in e["argv"][-1] for e in events), events
      assert (st_same / "last-grimoire-home-commit").read_text().strip() == "deadbeef1234567890"

      # 3b. Partial interrupted switch (current/manifest.json updated to desired,
      #     but generations/$gen/manifest.json still old) MUST NOT skip switch!
      res, events, st_partial_live = run_case(
          "partial-live",
          seed_kwargs={
              "live_manifest": same_manifest,
              "gen_manifest": {
                  "version": 3,
                  "files": [{"type": "symlink", "target": "/home/jungblee/.bashrc", "source": "/nix/store/old-bashrc", "clobber": False}],
              },
              "packages": same_pkgs,
          },
      )
      assert res.returncode == 0, res.stderr
      assert any(e["cmd"] == "ssh" and "expire-generations" in e["argv"][-1] for e in events), events
      assert (st_partial_live / "last-grimoire-home-commit").read_text().strip() == "deadbeef1234567890"

      # 3c. Mismatched current-profile symlink MUST NOT skip switch; and if switch
      #     exits 0 without committing consistent desired state, marker stays unset.
      res, events, st_bad_prof = run_case(
          "bad-profile",
          seed_kwargs={"live_manifest": same_manifest, "packages": same_pkgs, "wrong_profile_target": True},
          extra_env={"VMB_SKIP_POST_STATE": "1"},
      )
      assert res.returncode == 0, res.stderr
      assert any(e["cmd"] == "ssh" and "expire-generations" in e["argv"][-1] for e in events), events
      assert not (st_bad_prof / "last-grimoire-home-commit").exists()

      # 4. Offline grimoire falls back cleanly to local Vega build + Attic push, leaves
      #    grimoire home marker unset, and catches up only grimoire home on next run.
      res, events, st_off = run_case("offline", extra_env={"VMB_SSH_OPEN_RC": "255"})
      assert res.returncode == 0, res.stderr
      assert not any(e["cmd"] == "nix" and e["argv"][:2] == ["copy", "--derivation"] for e in events), events
      assert len([e for e in events if e["cmd"] == "attic" and e["argv"][0] == "push"]) == 2, events
      assert (st_off / "last-built-commit").read_text().strip() == "deadbeef1234567890"
      assert not (st_off / "last-grimoire-home-commit").exists()

      res, events, _ = run_case("offline-catchup", state=st_off)
      assert res.returncode == 0, res.stderr
      assert not any(e["cmd"] == "attic" for e in events), events
      assert any(e["cmd"] == "ssh" and "expire-generations" in e["argv"][-1] for e in events), events
      assert (st_off / "last-grimoire-home-commit").read_text().strip() == "deadbeef1234567890"

      # 5. Mid-build grimoire failure or Hjem switch failure stays non-fatal to Vega build.
      res, events, st_hmfail = run_case("hmfail", extra_env={"VMB_GRIMOIRE_HJEM_RC": "1"})
      assert res.returncode == 0, res.stderr
      assert (st_hmfail / "last-built-commit").read_text().strip() == "deadbeef1234567890"
      assert not (st_hmfail / "last-grimoire-home-commit").exists()

      res, events, _ = run_case("midfail", extra_env={"VMB_REMOTE_RC": "1"})
      assert res.returncode == 0, res.stderr
      assert len([e for e in events if e["cmd"] == "attic" and e["argv"][0] == "push"]) == 2, events
      assert any(e["cmd"] == "ssh" and "nix-store --delete" in e["argv"][-1] for e in events), events
      assert any(e["cmd"] == "ssh" and "expire-generations" in e["argv"][-1] for e in events), events
      assert any(e["cmd"] == "ssh" and "-O" in e["argv"] for e in events), events

      # 6. Partial remote --keep-going failure still copies back succeeded outputs, deletes them
      #    along with uploaded drvs, and keeps the ControlMaster open for Home Manager sync.
      res, events, _ = run_case(
          "partial-offload",
          extra_env={"VMB_REMOTE_RC": "1", "VMB_REMOTE_PARTIAL_OUT": "/nix/store/out-niri"},
      )
      assert res.returncode == 0, res.stderr
      copies = [e for e in events if e["cmd"] == "nix" and e["argv"][:3] == ["copy", "--no-check-sigs", "--substitute-on-destination"]]
      assert len(copies) == 1 and copies[0]["argv"][-1] == "/nix/store/out-niri", copies
      deletes = [e for e in events if e["cmd"] == "ssh" and "nix-store --delete" in e["argv"][-1]]
      assert len(deletes) == 1 and "/nix/store/out-niri" in deletes[0]["argv"][-1], deletes
      assert any(e["cmd"] == "ssh" and "expire-generations" in e["argv"][-1] for e in events), events

      # 7. A single failing host does not block remaining hosts, grimoire cleanup/sync, or GC,
      #    leaves last-built-commit unset, and exits non-zero.
      res, events, st_hostfail = run_case("hostfail", extra_env={"VMB_FAIL_HOST": "orion"})
      assert res.returncode == 1, res.stderr
      pushes = [e for e in events if e["cmd"] == "attic" and e["argv"][:2] == ["push", "vega:nixconf"]]
      assert len(pushes) == 1 and pushes[0]["argv"][2].endswith("result-torvalds"), pushes
      assert any(e["cmd"] == "ssh" and "nix-store --delete" in e["argv"][-1] for e in events), events
      assert any(e["cmd"] == "nix" and e["argv"] == ["store", "gc"] for e in events), events
      assert not (st_hostfail / "last-built-commit").exists()
      assert (st_hostfail / "last-grimoire-home-commit").read_text().strip() == "deadbeef1234567890"

      # 8. Failed copy-back keeps the SSH session alive so remote cleanup still deletes
      #    realized outputs + drvs on grimoire and Home Manager sync still runs; SSH 255
      #    during cleanup logs honestly instead of claiming paths were deleted.
      res, events, st_copyfail = run_case("copyfail", extra_env={"VMB_COPY_BACK_RC": "1"})
      assert res.returncode == 0, res.stderr
      deletes = [e for e in events if e["cmd"] == "ssh" and "nix-store --delete" in e["argv"][-1]]
      assert len(deletes) == 1, deletes
      assert "/nix/store/out-niri" in deletes[0]["argv"][-1] and "/nix/store/111-niri.drv" in deletes[0]["argv"][-1], deletes
      assert any(e["cmd"] == "ssh" and "expire-generations" in e["argv"][-1] for e in events), events
      assert (st_copyfail / "last-grimoire-home-commit").read_text().strip() == "deadbeef1234567890"

      res, events, _ = run_case("del255", extra_env={"VMB_DELETE_RC": "255"})
      assert res.returncode == 0, res.stderr
      assert "may remain on grimoire" in res.stderr and "cleaned " not in res.stderr, res.stderr
  PY
  touch "$out"
''
