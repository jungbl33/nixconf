{
  lib,
  neumann,
  pkgs,
  torvalds,
  turing,
}:
let
  workstations = {
    inherit
      neumann
      torvalds
      turing
      ;
  };
  torvaldsCfg = torvalds.config;
  guestHjem = torvaldsCfg.hjem.users.guest;
  jungbleeHjem = torvaldsCfg.hjem.users.jungblee;
  noctaliaBin = lib.getExe guestHjem.programs.noctalia.package;
  wifiHelper = import ../home/desktop/noctalia-wifi-helper { inherit pkgs; };

  forbiddenGuestPackages = [
    "1password"
    "1password-cli"
    "antigravity-cli"
    "aven"
    "aven-desktop"
    "beeper"
    "claude-code"
    "codex"
    "gh"
    "grimoire-build"
    "host-setup-ai"
    "host-setup-gh"
    "host-setup-gui-apps"
    "host-setup-onepassword"
    "obsidian"
    "t3code"
    "telegram-desktop"
    "watchman"
  ];
  guestPkgNames = map lib.getName guestHjem.packages;
  leakedGuestPackages = builtins.filter (
    name: builtins.elem name guestPkgNames
  ) forbiddenGuestPackages;

  forbiddenGuestHomeFiles = [
    ".claude/CLAUDE.md"
    ".codex/AGENTS.md"
    ".gemini/AGENTS.md"
    ".ssh/config"
    ".ssh/rc"
  ];
  leakedGuestHomeFiles = builtins.filter (path: guestHjem.files ? ${path}) forbiddenGuestHomeFiles;

  forbiddenGuestXdgFiles = [
    "aerc/accounts.conf"
    "jj/conf.d/10-identity.toml"
    "jj/conf.d/20-signing.toml"
    "systemd/user/t3code.service"
    "systemd/user/zed-settings-sync.service"
    "systemd/user/obsidian-settings-sync.service"
  ];
  leakedGuestXdgFiles = builtins.filter (
    path: guestHjem.xdg.config.files ? ${path}
  ) forbiddenGuestXdgFiles;

  guestBarEnd = guestHjem.programs.noctalia.settings.bar.default.end;
  guestNftContent = torvaldsCfg.networking.nftables.tables.guest-isolation.content;
  guestNiriConfig = guestHjem.xdg.config.files."niri/config.kdl".source;
  jungbleeWhichKey = jungbleeHjem.xdg.config.files."wlr-which-key/config.yaml".source;
  wifiHelperPy = ../home/desktop/noctalia-wifi-helper/wifi-helper.py;
  nmcliBin = lib.getExe' torvaldsCfg.networking.networkmanager.package "nmcli";
  tmpfilesBin = lib.getExe' torvaldsCfg.systemd.package "systemd-tmpfiles";

  # Boot-only cleanup shared by every workstation (including persisted
  # /var/lib/hjem guest state), then the rule that empties /home/guest where
  # the root itself persists.
  commonBootRules = [
    "r! /var/log/journal/*/user-1999*.journal* - - - -"
    "r! /var/lib/AccountsService/users/guest - - - -"
    "r! /var/lib/AccountsService/icons/guest - - - -"
    "r! /var/lib/hjem/manifest-guest.json - - - -"
    "r! /var/lib/hjem/actions-guest.json - - - -"
    "R! /var/lib/hjem/gc-roots-guest - - - -"
  ];
  persistentRootRules = [
    "D! /home/guest 0700 guest guest -"
  ];
  keyfileGuard =
    cfg:
    lib.findFirst (lib.hasSuffix "/bin/remove-guest-keyfiles") "missing" (
      map toString cfg.systemd.services.NetworkManager.serviceConfig.ExecStartPre
    );
  bootOnlyReset =
    cfg:
    let
      ephemeralRoot = cfg.preservation.enable or false;
      rules = cfg.systemd.tmpfiles.rules;
      polkit = cfg.security.polkit.extraConfig;
    in
    lib.all (rule: builtins.elem rule rules) commonBootRules
    && lib.all (rule: builtins.elem rule rules == !ephemeralRoot) persistentRootRules
    && cfg.boot.tmp.cleanOnBoot == !ephemeralRoot
    && !(ephemeralRoot && cfg.preservation.preserveAt."/persist".users ? guest)
    && !(lib.any (lib.hasPrefix "guest-") (builtins.attrNames cfg.systemd.services))
    && !(lib.hasInfix "pam_exec.so" cfg.security.pam.services.greetd.text)
    && builtins.elem "multi-user.target" cfg.systemd.targets.hjem.wantedBy
    && builtins.elem "hjem.target" cfg.systemd.services.greetd.after
    && !(builtins.elem "hjem.target" cfg.systemd.services.greetd.wants)
    && lib.hasPrefix "+/nix/store/" (keyfileGuard cfg)
    && lib.all (action: lib.hasInfix "action.id == \"${action}\"" polkit) [
      "org.freedesktop.login1.set-self-linger"
      "org.freedesktop.accounts.change-own-user-data"
      "org.freedesktop.NetworkManager.wifi.share.open"
      "org.freedesktop.NetworkManager.wifi.share.protected"
    ]
    && lib.any (
      limit: limit.domain == "guest" && limit.type == "hard" && limit.item == "core" && limit.value == "0"
    ) cfg.security.pam.loginLimits
    && cfg.systemd.services."user@1999".overrideStrategy == "asDropin"
    && cfg.systemd.services."user@1999".serviceConfig.LimitCORE == 0;
in
assert lib.assertMsg
  (lib.all (
    host:
    let
      cfg = host.config;
      gUser = cfg.users.users.guest;
      gHjem = cfg.hjem.users.guest;
      jHjem = cfg.hjem.users.jungblee;
      greetdPam = builtins.unsafeDiscardStringContext cfg.security.pam.services.greetd.text;
      loginPam = builtins.unsafeDiscardStringContext cfg.security.pam.services.login.text;
      suPam = builtins.unsafeDiscardStringContext cfg.security.pam.services.su.text;
      sudoPam = builtins.unsafeDiscardStringContext cfg.security.pam.services.sudo.text;
      tailscaledPre = cfg.systemd.services.tailscaled.serviceConfig.ExecStartPre or [ ];
    in
    gUser.isNormalUser
    && gUser.uid == 1999
    && gUser.group == "guest"
    && gUser.home == "/home/guest"
    && gUser.homeMode == "700"
    && gUser.hashedPassword == "!"
    && !gUser.linger
    && gUser.extraGroups == [ ]
    && !gUser.autoSubUidGidRange
    && (gUser.subUidRanges or [ ]) == [ ]
    && (gUser.subGidRanges or [ ]) == [ ]
    && gUser.openssh.authorizedKeys.keys == [ ]
    && builtins.elem "guest" (cfg.services.openssh.settings.DenyUsers or [ ])
    &&
      (cfg.nix.settings.allowed-users or [ ]) == [
        "root"
        "jungblee"
      ]
    && !(builtins.elem "guest" (cfg.nix.settings.trusted-users or [ ]))
    && !(builtins.elem "guest" (cfg.programs._1password-gui.polkitPolicyOwners or [ ]))
    && builtins.elem "A+ /run/tailscale - - - - u:guest:---" cfg.systemd.tmpfiles.rules
    && lib.any (cmd: lib.hasInfix "setfacl -m u:guest:--- /run/tailscale" cmd) tailscaledPre
    && cfg.services.displayManager.noctalia-greeter.settings.auth.allow_empty_password
    && lib.hasInfix "pam_succeed_if.so quiet user = guest" greetdPam
    && bootOnlyReset cfg
    && !(lib.hasInfix "guest" loginPam)
    && !(lib.hasInfix "guest" suPam)
    && !(lib.hasInfix "guest" sudoPam)
    && cfg.networking.nftables.enable
    && cfg.networking.nftables.tables ? guest-isolation
    && gHjem.enable
    && !gHjem.clobberFiles
    && !gHjem.programs.noctalia.settings.lockscreen.enabled
    && !gHjem.programs.noctalia.settings.shell.polkit_agent
    && gHjem.programs.noctalia.settings.plugin_settings."jungbl33/wifi-helper".memory_only
    && builtins.elem "jungbl33/wifi-helper" jHjem.programs.noctalia.settings.plugins.enabled
    && !jHjem.programs.noctalia.settings.plugin_settings."jungbl33/wifi-helper".memory_only
  ) (builtins.attrValues workstations))
  "All workstations must enforce identical ephemeral guest security, subuid, nix-daemon, tailscale ACL, PAM, systemd, nftables, and Wi-Fi helper contracts.";
assert lib.assertMsg (
  leakedGuestPackages == [ ]
) "Guest account must not receive personal packages: ${toString leakedGuestPackages}";
assert lib.assertMsg (
  leakedGuestHomeFiles == [ ]
) "Guest account must not receive personal home files: ${toString leakedGuestHomeFiles}";
assert lib.assertMsg (
  leakedGuestXdgFiles == [ ]
) "Guest account must not receive personal XDG files: ${toString leakedGuestXdgFiles}";
assert lib.assertMsg (
  builtins.elem "guest_wifi" guestBarEnd && !(builtins.elem "network" guestBarEnd)
) "Guest Noctalia bar must replace built-in network widget with guest_wifi.";
assert lib.assertMsg (
  !(guestHjem.programs.noctalia.settings.widget ? network)
  && guestHjem.programs.noctalia.settings.widget.guest_wifi.type == "jungbl33/wifi-helper:wifi"
) "Guest Noctalia widget table must bind guest_wifi to jungbl33/wifi-helper:wifi.";
assert lib.assertMsg
  (
    lib.hasInfix ''meta skuid 1999 oifname "tailscale0"'' guestNftContent
    && lib.hasInfix "meta skuid 1999 ip daddr 100.64.0.0/10" guestNftContent
    && lib.hasInfix "meta skuid 1999 ip6 daddr fd7a:115c:a1e0::/48" guestNftContent
    && lib.hasInfix ''meta skuid 1999 oifname "lo" ip daddr 127.0.0.53 meta l4proto { tcp, udp } th dport 53 accept'' guestNftContent
    && lib.hasInfix ''meta skuid 1999 oifname "lo" meta l4proto tcp reject with tcp reset'' guestNftContent
    && lib.hasInfix ''meta skuid 1999 oifname "lo" reject with icmpx type admin-prohibited'' guestNftContent
    && lib.hasInfix "type filter hook forward priority 0; policy accept;" guestNftContent
    && lib.hasInfix ''oifname "tailscale0" reject with icmpx type admin-prohibited'' guestNftContent
    && lib.hasInfix "  ip daddr 100.64.0.0/10 reject with icmpx type admin-prohibited" guestNftContent
    && lib.hasInfix "  ip6 daddr fd7a:115c:a1e0::/48 reject with icmpx type admin-prohibited" guestNftContent
  )
  "Guest nftables table must block tailnet on both output and forward chains and default-deny loopback except 127.0.0.53:53 DNS.";
pkgs.runCommand "workstation-guest-contract" { } ''
  # 1. Lint the in-repo Noctalia Wi-Fi helper plugin with Noctalia's own linter.
  export XDG_DATA_HOME="$TMPDIR/empty-data"
  mkdir -p "$XDG_DATA_HOME"
  ${noctaliaBin} plugins lint ${wifiHelper.pluginSource}/wifi-helper

  # 2. Validate guest Noctalia config with zero plugin_settings warnings and
  #    verify guest Niri config has no lockscreen shortcut while jungblee's
  #    System -> More menu exposes the on-demand 42 / temporary Wi-Fi panel.
  val_out="$(${noctaliaBin} config validate ${
    guestHjem.xdg.config.files."noctalia/config.toml".source
  } 2>&1)"
  if ${pkgs.gnugrep}/bin/grep -Fq 'plugin_settings.jungbl33/wifi-helper' <<<"$val_out"; then
    echo "guest noctalia config validate warned on wifi-helper plugin_settings: $val_out" >&2
    exit 1
  fi
  if ${pkgs.gnugrep}/bin/grep -Ev '^[[:space:]]*//' ${guestNiriConfig} | ${pkgs.gnugrep}/bin/grep -Eq 'session.*lock|lock-and-suspend'; then
    echo "guest niri config must not bind a session lock action" >&2
    exit 1
  fi
  ${pkgs.gnugrep}/bin/grep -Fq 'panel-toggle jungbl33/wifi-helper:wifi-panel' ${jungbleeWhichKey}

  # 3. Exercise wifi-helper.py against stubbed nmcli (escaping, OWE classification,
  #    explicit system-ca-certs yes/no + domain-suffix-match, leading-dash SSIDs,
  #    preserving disk-saved user profiles, persistent deduplication, timeout cleanup,
  #    and zero passwords in argv).
  ${lib.getExe pkgs.python3} - \
    ${lib.escapeShellArg "${wifiHelperPy}"} \
    ${lib.escapeShellArg pkgs.runtimeShell} <<'PY'
  import getpass
  import importlib.util
  import json
  import os
  import subprocess
  import sys
  import tempfile
  from pathlib import Path

  helper_py, runtime_shell = sys.argv[1:]

  # Direct unit checks on NetworkManager passwd-file escaping edge cases.
  spec = importlib.util.spec_from_file_location("wifi_helper", helper_py)
  mod = importlib.util.module_from_spec(spec)
  assert spec and spec.loader
  spec.loader.exec_module(mod)
  assert mod.encode_nm_passwd_value("") == ""
  assert mod.encode_nm_passwd_value(" ") == "\\ "
  assert mod.encode_nm_passwd_value("  ") == "\\ \\ "
  assert mod.encode_nm_passwd_value("\\ ") == "\\\\\\ "
  assert mod.encode_nm_passwd_value(" a\\b ") == "\\ a\\\\b\\ "
  assert mod.encode_nm_passwd_value("\tmid space\t") == "\\\tmid space\\\t"
  assert mod.classify_security("OWE") == "owe"
  assert mod.classify_security("OWE-TM") == "open"
  assert mod.classify_security("WPA2 802.1X") == "eap"
  assert mod.classify_security("WPA2 WPA3") == "wpa"

  with tempfile.TemporaryDirectory(prefix="wifi-helper-test-") as tmp:
      root = Path(tmp)
      stubs = root / "stubs"
      stubs.mkdir()
      runtime_dir = root / "run"
      runtime_dir.mkdir(mode=0o700)
      log_file = root / "nmcli.jsonl"

      nmcli_stub = stubs / "nmcli"
      nmcli_stub.write_text(
          f"#!{runtime_shell}\n"
          f'{sys.executable} - "$@" <<\'EOF\'\n'
          'import json, os, pathlib, stat, sys\n'
          'argv = sys.argv[1:]\n'
          'pw_mode = None\n'
          'pw_body = None\n'
          'if "passwd-file" in argv:\n'
          '    p = pathlib.Path(argv[argv.index("passwd-file") + 1])\n'
          '    pw_mode = stat.S_IMODE(p.stat().st_mode)\n'
          '    pw_body = p.read_text(encoding="utf-8")\n'
          'with open(os.environ["NMCLI_LOG"], "a") as fh:\n'
          '    fh.write(json.dumps({"argv": argv, "pw_mode": pw_mode, "pw_body": pw_body}) + "\\n")\n'
          'if argv == ["-t", "-e", "yes", "-f", "DEVICE,TYPE,STATE", "device", "status"]:\n'
          '    print("wlp2s0:wifi:connected")\n'
          '    print("enp5s0:ethernet:unavailable")\n'
          'elif "device" in argv and "wifi" in argv and "list" in argv:\n'
          '    print("*:42\\\\:Campus:82:WPA2 802.1X:▂▄▆█")\n'
          '    print(" :42\\\\:Campus:40:WPA2 802.1X:▂▄__")\n'
          '    print(" :Cafe\\\\:Guest:65:WPA2:▂▄▆_")\n'
          '    print(" :EnhancedOpen:60:OWE:▂▄▆_")\n'
          '    print(" :TransitionOpen:58:OWE-TM:▂▄__")\n'
          '    print(" :FreeOpen:55:--:▂▄__")\n'
          'elif argv == ["-t", "-e", "yes", "-f", "UUID,NAME,TYPE,DEVICE", "connection", "show", "--active"]:\n'
          '    print("11111111-1111-1111-1111-111111111111:42\\\\:Campus:802-11-wireless:wlp2s0")\n'
          'elif argv == ["-t", "-e", "yes", "-f", "UUID,NAME,TYPE,FILENAME", "connection", "show"]:\n'
          '    print("11111111-1111-1111-1111-111111111111:42\\\\:Campus:802-11-wireless:/etc/NetworkManager/system-connections/42.nmconnection")\n'
          '    print("22222222-2222-2222-2222-222222222222:noctalia-temp-OldGuest:802-11-wireless:/var/run/NetworkManager/system-connections/tmp.nmconnection")\n'
          '    print("44444444-4444-4444-4444-444444444444:PersonalDiskProfile:802-11-wireless:/etc/NetworkManager/system-connections/personal.nmconnection")\n'
          '    print("55555555-5555-5555-5555-555555555555:noctalia-temp-DiskSpoof:802-11-wireless:/etc/NetworkManager/system-connections/spoof.nmconnection")\n'
          'elif "-g" in argv and "connection.permissions" in argv:\n'
          '    # Mimic real NM 1.58.1: escapes `:` as `\\:` unless `-e no` is passed.\n'
          '    unescaped = "-e" in argv and argv[argv.index("-e") + 1] == "no"\n'
          '    sep = ":" if unescaped else "\\\\:"\n'
          '    if argv[-1] in ("22222222-2222-2222-2222-222222222222", "44444444-4444-4444-4444-444444444444", "55555555-5555-5555-5555-555555555555"):\n'
          '        print("user" + sep + os.environ["TEST_USER"])\n'
          '    else:\n'
          '        print("")\n'
          'elif argv[:2] == ["connection", "add"]:\n'
          '    print("Connection \x27test\x27 (33333333-3333-3333-3333-333333333333) successfully added.")\n'
          'elif "up" in argv and "connection" in argv:\n'
          '    if os.environ.get("NMCLI_UP_FAIL") == "1":\n'
          '        sys.stderr.write("Error: Secrets were required, but not provided.\\n")\n'
          '        sys.exit(4)\n'
          'EOF\n'
      )
      nmcli_stub.chmod(0o700)

      cur_user = getpass.getuser()

      def run_helper(args, extra_env=None):
          log_file.unlink(missing_ok=True)
          env = {
              **os.environ,
              "PATH": f"{stubs}:{os.environ['PATH']}",
              "XDG_RUNTIME_DIR": str(runtime_dir),
              "NMCLI_LOG": str(log_file),
              "TEST_USER": cur_user,
              **(extra_env or {}),
          }
          res = subprocess.run([sys.executable, helper_py, *args], env=env, text=True, capture_output=True, timeout=15)
          events = [json.loads(line) for line in log_file.read_text().splitlines()] if log_file.exists() else []
          assert list(runtime_dir.glob("nm-wifi-pw-*")) == [], f"leaked passwd-file: {list(runtime_dir.iterdir())}"
          return res, events

      # A. Scan unescapes '\:', deduplicates, and distinguishes OWE vs OWE-TM.
      res, _ = run_helper(["scan", "--rescan"])
      assert res.returncode == 0, res.stderr
      scan = json.loads(res.stdout)
      assert [n["ssid"] for n in scan["networks"]] == [
          "42:Campus", "Cafe:Guest", "EnhancedOpen", "TransitionOpen", "FreeOpen",
      ], scan
      assert scan["networks"][0]["mode"] == "eap" and scan["networks"][0]["in_use"] is True
      assert scan["networks"][1]["mode"] == "wpa"
      assert scan["networks"][2]["mode"] == "owe"
      assert scan["networks"][3]["mode"] == "open"
      assert scan["networks"][4]["mode"] == "open"

      # B. Status reports active SSID & UUID.
      res, _ = run_helper(["status"])
      assert res.returncode == 0
      st = json.loads(res.stdout)
      assert st["connected"] is True and st["ssid"] == "42:Campus" and st["uuid"] == "11111111-1111-1111-1111-111111111111", st

      # C. 42 802.1X connect (persistent, --skip-ca-cert): deletes existing persistent
      #    42:Campus profile ONLY AFTER `connection up` succeeds, sets system-ca-certs=no,
      #    escapes leading/trailing space + backslash.
      sec = runtime_dir / "sec-eap.tmp"
      sec.write_text(" S3cr3t\\Eap! \n", encoding="utf-8")
      res, events = run_helper([
          "connect", "--ssid=42:Campus", "--mode=eap",
          "--eap=peap", "--phase2=mschapv2",
          "--identity=jungblee", "--skip-ca-cert",
          f"--secret-file={sec}",
      ])
      assert res.returncode == 0, (res.stdout, res.stderr)
      assert not sec.exists(), "staged secret file must be unlinked"
      for ev in events:
          assert "S3cr3t" not in " ".join(ev["argv"]), f"secret leaked onto nmcli argv: {ev}"
      up_idx = next(i for i, e in enumerate(events) if "up" in e["argv"] and "connection" in e["argv"])
      del_idx = next(i for i, e in enumerate(events) if e["argv"] == ["connection", "delete", "uuid", "11111111-1111-1111-1111-111111111111"])
      assert del_idx > up_idx, "existing persistent profile must only be deleted after new activation succeeds"
      add_ev = next(e for e in events if e["argv"][:2] == ["connection", "add"])
      assert add_ev["argv"][add_ev["argv"].index("save") + 1] == "yes"
      assert add_ev["argv"][add_ev["argv"].index("802-1x.system-ca-certs") + 1] == "no"
      assert "802-1x.domain-suffix-match" not in add_ev["argv"]
      up_ev = events[up_idx]
      assert up_ev["pw_mode"] == 0o600 and up_ev["pw_body"] == "802-1x.password:\\ S3cr3t\\\\Eap!\\ \n", up_ev

      # C2. Failed persistent reconnect deletes ONLY the new UUID and preserves the existing saved profile.
      sec_retry = runtime_dir / "sec-eap-fail.tmp"
      sec_retry.write_text("WrongPass", encoding="utf-8")
      res, events = run_helper(
          ["connect", "--ssid=42:Campus", "--mode=eap", "--identity=jungblee", f"--secret-file={sec_retry}"],
          extra_env={"NMCLI_UP_FAIL": "1"},
      )
      assert res.returncode != 0 and not sec_retry.exists()
      dels = [e["argv"] for e in events if e["argv"][:2] == ["connection", "delete"]]
      assert dels == [["connection", "delete", "uuid", "33333333-3333-3333-3333-333333333333"]], dels

      # C3. Pure OWE sets wifi-sec.key-mgmt=owe with no secret required.
      res, events = run_helper(["connect", "--ssid=EnhancedOpen", "--mode=owe", "--memory-only"])
      assert res.returncode == 0, (res.stdout, res.stderr)
      add_ev = next(e for e in events if e["argv"][:2] == ["connection", "add"])
      assert add_ev["argv"][add_ev["argv"].index("wifi-sec.key-mgmt") + 1] == "owe"

      # D. Default 802.1X connect (NO --skip-ca-cert) explicitly sets system-ca-certs=yes
      #    and passes domain-suffix-match + handles leading-dash SSID & identity cleanly.
      sec_ca = runtime_dir / "sec-eap-ca.tmp"
      sec_ca.write_text("CampusPass", encoding="utf-8")
      res, events = run_helper([
          "connect", "--ssid=-eduroam", "--mode=eap",
          "--identity=-student@example.edu",
          "--domain-suffix-match=radius.example.edu",
          f"--secret-file={sec_ca}",
      ])
      assert res.returncode == 0, (res.stdout, res.stderr)
      add_ev = next(e for e in events if e["argv"][:2] == ["connection", "add"])
      assert add_ev["argv"][add_ev["argv"].index("ssid") + 1] == "-eduroam"
      assert add_ev["argv"][add_ev["argv"].index("802-1x.identity") + 1] == "-student@example.edu"
      assert add_ev["argv"][add_ev["argv"].index("802-1x.system-ca-certs") + 1] == "yes"
      assert add_ev["argv"][add_ev["argv"].index("802-1x.domain-suffix-match") + 1] == "radius.example.edu"

      # E. Memory-only guest WPA connect forces save=no, autoconnect=yes, psk-flags=0,
      #    connection.permissions user:<user>, deletes ONLY in-memory noctalia-temp-* profile
      #    (preserving BOTH disk-saved user profiles 4444 and 5555!), and unlinks secret.
      sec2 = runtime_dir / "sec-wpa.tmp"
      sec2.write_text("GuestPass123", encoding="utf-8")
      res, events = run_helper([
          "connect", "--ssid=Cafe:Guest", "--mode=wpa",
          "--memory-only", f"--secret-file={sec2}",
      ])
      assert res.returncode == 0, (res.stdout, res.stderr)
      assert not sec2.exists()
      for ev in events:
          assert "GuestPass123" not in " ".join(ev["argv"]), ev
      dels = [e["argv"] for e in events if e["argv"][:2] == ["connection", "delete"]]
      assert dels == [["connection", "delete", "uuid", "22222222-2222-2222-2222-222222222222"]], dels
      add_ev = next(e for e in events if e["argv"][:2] == ["connection", "add"])
      assert add_ev["argv"][add_ev["argv"].index("save") + 1] == "no"
      assert add_ev["argv"][add_ev["argv"].index("con-name") + 1] == "noctalia-temp-Cafe:Guest"
      assert add_ev["argv"][add_ev["argv"].index("connection.autoconnect") + 1] == "yes"
      assert add_ev["argv"][add_ev["argv"].index("connection.permissions") + 1] == f"user:{cur_user}"
      assert add_ev["argv"][add_ev["argv"].index("wifi-sec.psk-flags") + 1] == "0"
      up_ev = next(e for e in events if "up" in e["argv"] and "connection" in e["argv"])
      assert up_ev["pw_mode"] == 0o600 and up_ev["pw_body"] == "802-11-wireless-security.psk:GuestPass123\n", up_ev

      # F. Failed activation deletes the newly created UUID and still unlinks staged secret.
      sec3 = runtime_dir / "sec-fail.tmp"
      sec3.write_text("WrongPass", encoding="utf-8")
      res, events = run_helper(
          ["connect", "--ssid=Cafe:Guest", "--mode=wpa", "--memory-only", f"--secret-file={sec3}"],
          extra_env={"NMCLI_UP_FAIL": "1"},
      )
      assert res.returncode != 0 and not sec3.exists()
      assert any(e["argv"] == ["connection", "delete", "uuid", "33333333-3333-3333-3333-333333333333"] for e in events), events

      # G. Newline injection is rejected and unlinked before calling nmcli.
      sec4 = runtime_dir / "sec-inject.tmp"
      sec4.write_text("good\n802-1x.password:evil", encoding="utf-8")
      res, events = run_helper(["connect", "--ssid=Cafe:Guest", "--mode=wpa", "--memory-only", f"--secret-file={sec4}"])
      assert res.returncode != 0 and not sec4.exists() and events == [], (res, events)

      # H. TimeoutExpired during `nmcli connection up` deletes the created UUID and unlinks passwd-file.
      sec5 = runtime_dir / "sec-timeout.tmp"
      sec5.write_text("TimePass", encoding="utf-8")
      calls = []
      orig_run_nmcli = mod.run_nmcli
      def fake_run_nmcli(argv, *, timeout=30):
          calls.append(argv)
          if argv == ["-t", "-e", "yes", "-f", "DEVICE,TYPE,STATE", "device", "status"]:
              return subprocess.CompletedProcess(argv, 0, "wlp2s0:wifi:connected\n", "")
          if argv[:2] == ["connection", "add"]:
              return subprocess.CompletedProcess(argv, 0, "Connection 'x' (66666666-6666-6666-6666-666666666666) successfully added.\n", "")
          if "up" in argv and "connection" in argv:
              raise subprocess.TimeoutExpired(argv, timeout)
          return subprocess.CompletedProcess(argv, 0, "", "")
      mod.run_nmcli = fake_run_nmcli
      try:
          old_xdg = os.environ.get("XDG_RUNTIME_DIR")
          os.environ["XDG_RUNTIME_DIR"] = str(runtime_dir)
          rc = mod.cmd_connect(mod.parse_args([
              "connect", "--ssid=Cafe:Guest", "--mode=wpa", "--memory-only", f"--secret-file={sec5}",
          ]))
          assert rc == 1
          assert not sec5.exists()
          assert list(runtime_dir.glob("nm-wifi-pw-*")) == []
          assert ["connection", "delete", "uuid", "66666666-6666-6666-6666-666666666666"] in calls, calls
      finally:
          mod.run_nmcli = orig_run_nmcli
          if old_xdg is None:
              os.environ.pop("XDG_RUNTIME_DIR", None)
          else:
              os.environ["XDG_RUNTIME_DIR"] = old_xdg
  PY

  # 4. Exercise the boot-only tmpfiles rules and the NetworkManager keyfile sweep.
  bash ${./guest-boot-reset-test.sh} ${tmpfilesBin} ${
    pkgs.writeText "guest-boot-rules" (lib.concatLines (commonBootRules ++ persistentRootRules))
  } ${nmcliBin} ${lib.removePrefix "+" (keyfileGuard torvaldsCfg)}
  touch "$out"
''
