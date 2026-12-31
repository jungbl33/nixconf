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
  mailBackupSvc = cfg.systemd.services.restic-backups-vega-mail;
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
assert lib.assertMsg
  (
    builtins.elem "/srv" mailBackupSvc.unitConfig.RequiresMountsFor
    && builtins.elem "/var/lib/vega-mail-secrets/mail-restic-password" mailBackupSvc.unitConfig.ConditionPathExists
    && builtins.elem "/var/lib/stalwart/db" cfg.services.restic.backups.vega-mail.paths
    && builtins.elem "/srv/stalwart/blobs" cfg.services.restic.backups.vega-mail.paths
    && builtins.elem "/var/lib/bulwark" cfg.services.restic.backups.vega-mail.paths
    && (cfg.services.restic.backups.vega-mail.backupPrepareCommand or null) != null
    && (cfg.services.restic.backups.vega-mail.backupCleanupCommand or null) != null
    && cfg.systemd.services ? restic-copy-vega-mail-to-r2
    && (mailBackupSvc.serviceConfig.ExecStartPost or "") != ""
    && (cfg.systemd.services.restic-copy-vega-mail-to-r2.serviceConfig.ExecStartPost or "") != ""
    && cfg.systemd.services ? vega-mail-health
    && cfg.systemd.timers ? vega-mail-health
    && cfg.systemd.timers ? "acme-renew-mx.jungbl33.com"
    && findSysPkg "vega-mail-health" != null
  )
  "Vega mail backup must quiesce NVMe RocksDB + HDD blobs together and wire optional R2 off-site copy.";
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
    ${lib.escapeShellArg pkgs.runtimeShell} <<'PY'
  import json
  import os
  from pathlib import Path
  import subprocess
  import sys
  import tempfile

  script = sys.argv[1]
  runtime_shell = sys.argv[2]

  with tempfile.TemporaryDirectory() as tmp:
      work = Path(tmp)
      stubs = work / "stubs"
      stubs.mkdir()
      state_dir = work / "health"
      repo_dir = work / "repo"
      (repo_dir / "snapshots").mkdir(parents=True)
      r2_dir = work / "r2"
      r2_dir.mkdir()

      snap = repo_dir / "snapshots" / "4d0805dfdeadbeef"
      snap.write_text("encrypted-bytes\n")
      os.utime(snap, (1798454117, 1798454117))

      for fname in ("r2-mail-repository", "r2-mail-password", "r2-env"):
          (r2_dir / fname).write_text("TOP_SECRET_VALUE\n")

      systemctl_stub = stubs / "systemctl"
      systemctl_stub.write_text(
          f"#!{runtime_shell}\n"
          f'{sys.executable} - "$0" "$@" <<\'EOF\'\n'
          'import sys\n'
          'unit = sys.argv[-1]\n'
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
      # Record marker for mail-backup only; leave mail-r2-copy unmarked.
      subprocess.run(
          [sys.executable, script, "--state-dir", str(state_dir), "--mark-success", "mail-backup"],
          env=env,
          check=True,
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
      assert data["markers"]["mail_r2_copy_last_success"] is None
      assert data["units"]["restic-backups-vega-mail.service"]["result"] == "success"
      assert data["units"]["restic-copy-vega-mail-to-r2.service"]["result"] == "exit-code"
      assert data["units"]["restic-copy-vega-mail-to-r2.service"]["exec_main_status"] == 1
      assert data["timers"]["restic-copy-vega-mail-to-r2.timer"]["active_state"] == "active"
      assert data["timers"]["acme-renew-mx.jungbl33.com.timer"]["active_state"] == "active"
      assert str(work) in data["disks"] and data["disks"][str(work)]["total_bytes"] > 0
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
          'import json, os, sys\n'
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
          'if argv and "readlink -f" in argv[-1]:\n'
          '    print(os.environ.get("VMB_GRIMOIRE_CUR_HOME", "/nix/store/old-grimoire-home"))\n'
          '    sys.exit(0)\n'
          'if argv and "expire-generations" in argv[-1]:\n'
          '    sys.exit(int(os.environ.get("VMB_GRIMOIRE_HM_RC", "0")))\n'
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
          'if argv[:2] == ["eval", "--json"]:\n'
          '    print(json.dumps(["orion", "torvalds"]))\n'
          'elif argv[:2] == ["eval", "--raw"] and "homeConfigurations" in argv[-1]:\n'
          '    print(os.environ.get("VMB_GRIMOIRE_NEW_HOME", "/nix/store/new-grimoire-home"))\n'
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
          'import json, os, sys\n'
          'with open(os.environ["VMB_LOG"], "a") as fh:\n'
          '    fh.write(json.dumps({"cmd": "attic", "argv": sys.argv[2:]}) + "\\n")\n'
          'EOF\n'
      )
      attic_stub.chmod(0o700)

      def run_case(name, extra_args=None, extra_env=None, state=None):
          log_file.unlink(missing_ok=True)
          st = state or (work / f"state-{name}")
          st.mkdir(parents=True, exist_ok=True)
          key = st / "grimoire_ed25519"
          if not key.exists():
              key.write_text("dummy-key\n")
          (st / "cache-pubkey").write_text("nixconf:TESTKEY==\n")
          env = {
              **os.environ,
              "HOME": str(st / "home"),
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
          and "readlink -f" not in e["argv"][-1]
          and "expire-generations" not in e["argv"][-1]
      ]
      assert len(remote_builds) == 1, remote_builds
      remote_cmd = shlex.split(remote_builds[0]["argv"][-1])
      assert remote_cmd == [
          "nix", "--extra-experimental-features", "nix-command", "build",
          "--no-link", "--print-out-paths", "--cores", "12", "--max-jobs", "4", "--keep-going",
          "/nix/store/111-niri.drv^*", "/nix/store/222-aerc.drv^*",
      ], remote_cmd
      hm_switches = [e for e in events if e["cmd"] == "ssh" and "expire-generations" in e["argv"][-1]]
      assert len(hm_switches) == 1, hm_switches
      hm_cmd = hm_switches[0]["argv"][-1]
      assert "accept-flake-config false" in hm_cmd, hm_cmd
      assert "git+https://github.com/jungbl33/nixconf.git?ref=push-mlnyurqqulwu&rev=deadbeef1234567890#jungblee@grimoire" in hm_cmd, hm_cmd
      assert 'expire-generations "-7 days"' in hm_cmd and "nix store gc" not in hm_cmd, hm_cmd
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

      # 3. Unchanged grimoire Home Manager outPath skips remote switch while recording marker.
      res, events, st_same = run_case(
          "same-home",
          extra_env={"VMB_GRIMOIRE_CUR_HOME": "/nix/store/new-grimoire-home"},
      )
      assert res.returncode == 0, res.stderr
      assert not any(e["cmd"] == "ssh" and "expire-generations" in e["argv"][-1] for e in events), events
      assert (st_same / "last-grimoire-home-commit").read_text().strip() == "deadbeef1234567890"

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

      # 5. Mid-build grimoire failure or Home Manager switch failure stays non-fatal to Vega build.
      res, events, st_hmfail = run_case("hmfail", extra_env={"VMB_GRIMOIRE_HM_RC": "1"})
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
