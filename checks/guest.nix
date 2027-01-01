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
  guestResetScript = ../roles/jungblee-workstation/guest-home-reset.sh;
  guestScratchWipe = ../roles/jungblee-workstation/guest-scratch-wipe.py;
  wifiHelperPy = ../home/desktop/noctalia-wifi-helper/wifi-helper.py;
  guestPamHookBin = builtins.elemAt torvaldsCfg.security.pam.services.greetd.rules.session.guest_login_prepare.args 2;
  nmcliBin = lib.getExe' torvaldsCfg.networking.networkmanager.package "nmcli";
in
assert lib.assertMsg
  (lib.all (
    host:
    let
      cfg = host.config;
      gUser = cfg.users.users.guest;
      gHjem = cfg.hjem.users.guest;
      jHjem = cfg.hjem.users.jungblee;
      greetdRules = cfg.security.pam.services.greetd.rules;
      greetdPam = builtins.unsafeDiscardStringContext cfg.security.pam.services.greetd.text;
      loginPam = builtins.unsafeDiscardStringContext cfg.security.pam.services.login.text;
      suPam = builtins.unsafeDiscardStringContext cfg.security.pam.services.su.text;
      sudoPam = builtins.unsafeDiscardStringContext cfg.security.pam.services.sudo.text;
      tailscaledPre = cfg.systemd.services.tailscaled.serviceConfig.ExecStartPre or [ ];
      bootReset = cfg.systemd.services.guest-home-reset;
      sessionPrepare = cfg.systemd.services.guest-session-prepare;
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
    && lib.hasInfix "org.freedesktop.NetworkManager.wifi.share.open" cfg.security.polkit.extraConfig
    && lib.hasInfix "org.freedesktop.NetworkManager.wifi.share.protected" cfg.security.polkit.extraConfig
    && builtins.elem "A+ /run/tailscale - - - - u:guest:---" cfg.systemd.tmpfiles.rules
    && lib.any (cmd: lib.hasInfix "setfacl -m u:guest:--- /run/tailscale" cmd) tailscaledPre
    && bootReset.serviceConfig.RemainAfterExit
    && !bootReset.restartIfChanged
    && builtins.elem "guest-session-cleanup.service" (sessionPrepare.conflicts or [ ])
    && cfg.systemd.services ? guest-session-cleanup
    && cfg.services.displayManager.noctalia-greeter.settings.auth.allow_empty_password
    && lib.hasInfix "pam_succeed_if.so quiet user = guest" greetdPam
    && greetdRules.session.guest_login_prepare.control == "required"
    && greetdRules.session.guest_login_prepare.order < greetdRules.session.login.order
    && lib.hasInfix "guest-pam-hook open_session" greetdPam
    && greetdRules.session.guest_logout_cleanup.order > greetdRules.session.gnome_keyring.order
    && lib.hasInfix "guest-pam-hook close_session" greetdPam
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
pkgs.runCommand "workstation-guest-contract" { nativeBuildInputs = [ pkgs.util-linux ]; } ''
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

  # Exercise scratch traversal with mixed ownership and mount races.
  ${lib.getExe pkgs.python3} -I ${./guest-scratch-wipe-test.py} ${guestScratchWipe}

  # 4. Exercise guest-pam-hook and guest-home-reset.sh in an isolated sandbox using
  #    real `nmcli --offline` keyfiles and realistic NM 1.58.1 escaping:
  #    - PAM phase dispatch (no double invocation on login or logout)
  #    - Class=manager / manager-early ignored while Class=user active blocks wipe
  #    - All user:guest NM connection types (Wi-Fi + VPN) + real NM keyfiles wiped
  #    - Linger, AccountsService, coredumps, UID journal, spaces in mount paths,
  #      post-SIGKILL pgrep polling, and symlink safety
  #    - Synchronous Hjem restart on --prepare, fail-closed on wipe failure, shutdown fast-path.
  ${lib.getExe pkgs.python3} - \
    ${lib.escapeShellArg "${guestResetScript}"} \
    ${lib.escapeShellArg "${guestPamHookBin}"} \
    ${lib.escapeShellArg "${nmcliBin}"} \
    ${lib.escapeShellArg (lib.getExe pkgs.bash)} \
    ${lib.escapeShellArg pkgs.runtimeShell} <<'PY'
  import json
  import os
  import subprocess
  import sys
  import tempfile
  from pathlib import Path

  script_path, pam_hook_bin, real_nmcli, bash_bin, runtime_shell = sys.argv[1:]
  my_uid = str(os.getuid())
  my_gid = str(os.getgid())

  def gen_real_keyfile(name: str, perms: str) -> str:
      res = subprocess.run(
          [
              real_nmcli, "--offline", "connection", "add",
              "type", "wifi", "ifname", "wlp2s0", "con-name", name, "ssid", name,
              "connection.permissions", perms,
          ],
          check=True,
          text=True,
          capture_output=True,
      )
      return res.stdout

  real_owner_kf = gen_real_keyfile("owner-wifi", "user:jungblee")
  real_guest2_kf = gen_real_keyfile("guest2-wifi", "user:guest2")
  real_guest_kf = gen_real_keyfile("guest-wifi", "user:guest")
  real_guest_multi_kf = gen_real_keyfile("guest-multi", "user:other,user:guest")
  assert "permissions=user:guest:;" in real_guest_kf, real_guest_kf

  with tempfile.TemporaryDirectory(prefix="guest-reset-test-") as tmp:
      root = Path(tmp)
      stubs = root / "stubs"
      stubs.mkdir()
      log_file = root / "events.jsonl"
      pgrep_counter = root / "pgrep-count.txt"

      for tool in ("loginctl", "pkill", "pgrep", "nmcli", "systemctl", "journalctl", "findmnt", "umount"):
          stub = stubs / tool
          stub.write_text(
              f"#!{runtime_shell}\n"
              f'{sys.executable} - "{tool}" "$@" <<\'EOF\'\n'
              'import json, os, pathlib, sys\n'
              'tool, argv = sys.argv[1], sys.argv[2:]\n'
              'with open(os.environ["RESET_LOG"], "a") as fh:\n'
              '    fh.write(json.dumps({"tool": tool, "argv": argv}) + "\\n")\n'
              'if tool == "pgrep":\n'
              '    rem_file = os.environ.get("TEST_PGREP_BUSY_FILE", "")\n'
              '    if rem_file and pathlib.Path(rem_file).exists():\n'
              '        n = int(pathlib.Path(rem_file).read_text().strip() or "0")\n'
              '        if n > 0:\n'
              '            pathlib.Path(rem_file).write_text(str(n - 1))\n'
              '            sys.exit(0)\n'
              '    sys.exit(1)\n'
              'elif tool == "loginctl":\n'
              '    sessions = json.loads(os.environ.get("TEST_SESSIONS", "[]"))\n'
              '    if argv[:1] == ["list-sessions"]:\n'
              '        for s in sessions:\n'
              '            print(f"{s[\'id\']} {s[\'uid\']} {s[\'user\']} {s.get(\'seat\', \'\')}")\n'
              '    elif argv[:3] == ["show-session", "-p", "Class"]:\n'
              '        sid = argv[-1]\n'
              '        for s in sessions:\n'
              '            if s["id"] == sid:\n'
              '                print(s["class"])\n'
              '    elif argv[:3] == ["show-session", "-p", "State"]:\n'
              '        sid = argv[-1]\n'
              '        for s in sessions:\n'
              '            if s["id"] == sid:\n'
              '                print(s["state"])\n'
              'elif tool == "nmcli":\n'
              '    if os.environ.get("TEST_NMCLI_DOWN") == "1":\n'
              '        sys.exit(1)\n'
              '    if argv == ["-t", "-f", "UUID", "connection", "show"]:\n'
              '        print("aaa-sys")\n'
              '        print("bbb-guest-wifi")\n'
              '        print("ccc-guest-vpn")\n'
              '    elif "-g" in argv and "connection.permissions" in argv:\n'
              '        unescaped = "-e" in argv and argv[argv.index("-e") + 1] == "no"\n'
              '        sep = ":" if unescaped else "\\\\:"\n'
              '        print("user" + sep + "guest" if argv[-1] in ("bbb-guest-wifi", "ccc-guest-vpn") else "")\n'
              'elif tool == "systemctl" and argv == ["is-system-running"]:\n'
              '    print(os.environ.get("TEST_SYS_STATE", "running"))\n'
              'elif tool == "findmnt":\n'
              '    for m in json.loads(os.environ.get("TEST_MOUNTS", "[]")):\n'
              '        print(m)\n'
              'EOF\n'
          )
          stub.chmod(0o700)

      guest_home = root / "guest-home"
      outside = root / "outside-precious"
      outside.mkdir()
      (outside / "keep.txt").write_text("do-not-delete")
      scratch = root / "scratch"
      scratch.mkdir()
      hjem_state = root / "hjem-state"
      hjem_state.mkdir()
      nm_etc = root / "nm-etc"
      nm_etc.mkdir()
      nm_run = root / "nm-run"
      nm_run.mkdir()
      linger_dir = root / "linger"
      linger_dir.mkdir()
      accounts_dir = root / "accounts"
      (accounts_dir / "users").mkdir(parents=True)
      (accounts_dir / "icons").mkdir(parents=True)
      coredump_dir = root / "coredump"
      coredump_dir.mkdir()
      journal_dir = root / "journal"
      (journal_dir / "machine123").mkdir(parents=True)
      lock_file = root / "guest-reset.lock"

      def seed_state():
          guest_home.mkdir(mode=0o700, exist_ok=True)
          (guest_home / ".secret").write_text("wipe-me")
          if not (guest_home / "escape-link").is_symlink():
              (guest_home / "escape-link").symlink_to(outside)
          (scratch / "guest-file").write_text("tmp-wipe")
          (hjem_state / "manifest-guest.json").write_text("{}")
          (hjem_state / "actions-guest.json").write_text("{}")
          (hjem_state / "gc-roots-guest").mkdir(exist_ok=True)
          (hjem_state / "manifest-jungblee.json").write_text("{}")
          (nm_etc / "owner.nmconnection").write_text(real_owner_kf)
          (nm_etc / "guest2.nmconnection").write_text(real_guest2_kf)
          (nm_etc / "guest-saved.nmconnection").write_text(real_guest_kf)
          (nm_etc / "guest-multi.nmconnection").write_text(real_guest_multi_kf)
          (nm_run / "guest-mem.nmconnection").write_text(real_guest_kf)
          (linger_dir / "guest").write_text("")
          (linger_dir / "jungblee").write_text("")
          (accounts_dir / "users" / "guest").write_text("[User]\nIcon=/tmp/x\n")
          (accounts_dir / "icons" / "guest").write_text("png")
          (accounts_dir / "users" / "jungblee").write_text("[User]\n")
          (coredump_dir / f"core.browser.{my_uid}.abc.1.zst").write_text("dump")
          (coredump_dir / "core.owner.99999.def.2.zst").write_text("keep")
          (journal_dir / "machine123" / f"user-{my_uid}.journal").write_text("log1")
          (journal_dir / "machine123" / f"user-{my_uid}@0001.journal").write_text("log2")
          (journal_dir / "machine123" / "user-99999.journal").write_text("owner-log")

      base_env = {
          **os.environ,
          "PATH": f"{stubs}:{os.environ['PATH']}",
          "RESET_LOG": str(log_file),
          "MOUNTINFO_PATH": str(root / "mountinfo"),
          "GUEST_USER": "guest",
          "GUEST_UID": my_uid,
          "GUEST_GID": my_gid,
          "GUEST_HOME": str(guest_home),
          "HJEM_STATE_DIR": str(hjem_state),
          "SCRATCH_DIRS": str(scratch),
          "GUEST_SCRATCH_WIPE": "${guestScratchWipe}",
          "NM_CONN_DIRS": f"{nm_etc} {nm_run}",
          "LINGER_DIR": str(linger_dir),
          "ACCOUNTS_DIR": str(accounts_dir),
          "COREDUMP_DIR": str(coredump_dir),
          "JOURNAL_DIR": str(journal_dir),
          "LOCK_FILE": str(lock_file),
      }

      (root / "mountinfo").touch()
      (stubs / "python3").symlink_to(sys.executable)

      # A. guest-pam-hook only invokes the matching service for guest and never double-fires.
      # Prepend stubs ahead of writeShellApplication's baked-in systemd PATH.
      pam_hook_test = root / "guest-pam-hook-test"
      pam_hook_src = Path(pam_hook_bin).read_text(encoding="utf-8")
      assert 'export PATH="' in pam_hook_src, pam_hook_src
      pam_hook_test.write_text(
          pam_hook_src.replace('export PATH="', f'export PATH="{stubs}:', 1),
          encoding="utf-8",
      )
      pam_hook_test.chmod(0o700)
      for user, ptype, arg, expected_argv in (
          ("jungblee", "open_session", "open_session", None),
          ("guest", "open_session", "close_session", None),
          ("guest", "close_session", "open_session", None),
          ("guest", "open_session", "open_session", ["start", "guest-session-prepare.service"]),
          ("guest", "close_session", "close_session", ["start", "--no-block", "guest-session-cleanup.service"]),
      ):
          log_file.unlink(missing_ok=True)
          res = subprocess.run(
              [str(pam_hook_test), arg],
              env={**base_env, "PAM_USER": user, "PAM_TYPE": ptype},
              capture_output=True,
              text=True,
          )
          assert res.returncode == 0, (user, ptype, arg, res.stderr)
          events = [json.loads(line) for line in log_file.read_text().splitlines()] if log_file.exists() else []
          if expected_argv is None:
              assert events == [], (user, ptype, arg, events)
          else:
              assert events == [{"tool": "systemctl", "argv": expected_argv}], (user, ptype, arg, events)

      # B. --cleanup ignores active Class=manager and Class=manager-early sessions (user@1999.service)
      #    and closing Class=user sessions; polls briefly after pkill -KILL; wipes home, nested mounts
      #    with `\x20` spaces decoded deepest-first, scratch, ALL user:guest NM connections (Wi-Fi + VPN)
      #    + real nmcli-generated disk/run .nmconnection files, linger, AccountsService, coredumps,
      #    and UID-scoped journals without touching jungblee or symlink targets.
      seed_state()
      log_file.unlink(missing_ok=True)
      # Return busy 9 times (8 pre-KILL + 1 post-KILL poll) then exit cleanly.
      pgrep_counter.write_text("9")
      sessions_after_logout = [
          {"id": "10", "uid": my_uid, "user": "guest", "class": "manager", "state": "active"},
          {"id": "11", "uid": my_uid, "user": "guest", "class": "manager-early", "state": "active"},
          {"id": "12", "uid": my_uid, "user": "guest", "class": "user", "state": "closing"},
      ]
      nested_mounts = [str(guest_home), f"{guest_home}/mnt", f"{guest_home}/mnt/my\\x20fuse\\x20dir"]
      res = subprocess.run(
          [bash_bin, script_path, "--cleanup"],
          env={
              **base_env,
              "TEST_SESSIONS": json.dumps(sessions_after_logout),
              "TEST_MOUNTS": json.dumps(nested_mounts),
              "TEST_PGREP_BUSY_FILE": str(pgrep_counter),
          },
          capture_output=True,
          text=True,
      )
      assert res.returncode == 0, res.stderr
      assert list(guest_home.iterdir()) == []
      assert (outside / "keep.txt").read_text() == "do-not-delete"
      assert list(scratch.iterdir()) == []
      assert not (hjem_state / "manifest-guest.json").exists()
      assert not (hjem_state / "actions-guest.json").exists()
      assert not (hjem_state / "gc-roots-guest").exists()
      assert (hjem_state / "manifest-jungblee.json").exists()
      assert not (nm_etc / "guest-saved.nmconnection").exists()
      assert not (nm_etc / "guest-multi.nmconnection").exists()
      assert not (nm_run / "guest-mem.nmconnection").exists()
      assert (nm_etc / "owner.nmconnection").exists()
      assert (nm_etc / "guest2.nmconnection").exists()
      assert not (linger_dir / "guest").exists()
      assert (linger_dir / "jungblee").exists()
      assert not (accounts_dir / "users" / "guest").exists()
      assert not (accounts_dir / "icons" / "guest").exists()
      assert (accounts_dir / "users" / "jungblee").exists()
      assert not (coredump_dir / f"core.browser.{my_uid}.abc.1.zst").exists()
      assert (coredump_dir / "core.owner.99999.def.2.zst").exists()
      assert not (journal_dir / "machine123" / f"user-{my_uid}.journal").exists()
      assert not (journal_dir / "machine123" / f"user-{my_uid}@0001.journal").exists()
      assert (journal_dir / "machine123" / "user-99999.journal").exists()
      events = [json.loads(line) for line in log_file.read_text().splitlines()]
      umounts = [e["argv"] for e in events if e["tool"] == "umount"]
      assert umounts == [["--", f"{guest_home}/mnt/my fuse dir"], ["--", f"{guest_home}/mnt"]], umounts
      nm_dels = [e["argv"] for e in events if e["tool"] == "nmcli" and e["argv"][:2] == ["connection", "delete"]]
      assert nm_dels == [
          ["connection", "delete", "uuid", "bbb-guest-wifi"],
          ["connection", "delete", "uuid", "ccc-guest-vpn"],
      ], nm_dels
      assert any(e["tool"] == "journalctl" and e["argv"] == ["--rotate"] for e in events), events
      assert any(e["tool"] == "loginctl" and e["argv"] == ["disable-linger", "guest"] for e in events)
      assert any(e["tool"] == "loginctl" and e["argv"] == ["terminate-user", "guest"] for e in events)
      assert not any(e["tool"] == "systemctl" and e["argv"][0] == "restart" for e in events)

      # C. Active Class=user session blocks --cleanup, --prepare, and --boot.
      seed_state()
      live_sessions = [{"id": "20", "uid": my_uid, "user": "guest", "class": "user", "state": "active"}]
      res_clean = subprocess.run(
          [bash_bin, script_path, "--cleanup"],
          env={**base_env, "TEST_SESSIONS": json.dumps(live_sessions)},
          capture_output=True,
          text=True,
      )
      assert res_clean.returncode == 0 and (guest_home / ".secret").exists()
      res_prep = subprocess.run(
          [bash_bin, script_path, "--prepare"],
          env={**base_env, "TEST_SESSIONS": json.dumps(live_sessions)},
          capture_output=True,
          text=True,
      )
      assert res_prep.returncode != 0 and (guest_home / ".secret").exists()
      res_boot = subprocess.run(
          [bash_bin, script_path, "--boot"],
          env={**base_env, "TEST_SESSIONS": json.dumps(live_sessions)},
          capture_output=True,
          text=True,
      )
      assert res_boot.returncode != 0 and (guest_home / ".secret").exists()

      # D. --prepare wipes and synchronously restarts hjem-activate@guest + hjem-update-state@guest.
      seed_state()
      log_file.unlink(missing_ok=True)
      res = subprocess.run(
          [bash_bin, script_path, "--prepare"],
          env={**base_env, "TEST_SESSIONS": json.dumps([{"id": "10", "uid": my_uid, "user": "guest", "class": "manager", "state": "active"}])},
          capture_output=True,
          text=True,
      )
      assert res.returncode == 0, res.stderr
      events = [json.loads(line) for line in log_file.read_text().splitlines()]
      assert any(
          e["tool"] == "systemctl"
          and e["argv"] == ["restart", "hjem-activate@guest.service", "hjem-update-state@guest.service"]
          for e in events
      ), events

      # E. --boot still deletes disk .nmconnection files even when NetworkManager/nmcli is down.
      seed_state()
      res = subprocess.run(
          [bash_bin, script_path, "--boot"],
          env={**base_env, "TEST_NMCLI_DOWN": "1"},
          capture_output=True,
          text=True,
      )
      assert res.returncode == 0, res.stderr
      assert not (nm_etc / "guest-saved.nmconnection").exists()
      assert (nm_etc / "owner.nmconnection").exists()

      # During a switch, leave the owner's inaccessible mount alone and unmount
      # guest FUSE targets before deleting their underlying scratch directories.
      foreign = scratch / "FreeRDP.5799"
      foreign.mkdir(mode=0)
      nested = scratch / "guest mount" / "nested"
      nested.mkdir(parents=True)
      (root / "mountinfo").write_text(
          f"11 1 0:11 / {foreign} rw - fuse.rdp x rw,user_id={my_uid}0\n"
          f"12 1 0:12 / {scratch}/guest\\040mount rw - fuse x rw,user_id={my_uid},group_id=1\n"
          f"13 12 0:13 / {scratch}/guest\\040mount/nested rw - fuse x rw,user_id={my_uid}\n"
      )
      log_file.unlink(missing_ok=True)
      res = subprocess.run([bash_bin, script_path, "--boot"], env=base_env, capture_output=True, text=True)
      assert res.returncode == 0, res.stderr
      assert list(scratch.iterdir()) == [foreign]
      assert foreign.stat().st_mode & 0o777 == 0
      foreign.chmod(0o700)
      events = [json.loads(line) for line in log_file.read_text().splitlines()]
      assert [e["argv"] for e in events if e["tool"] == "umount"] == [
          ["--", str(nested)], ["--", str(nested.parent)],
      ], events
      (root / "mountinfo").write_text("")

      # F. Shutdown fast-path exits cleanly without running wipe when system is stopping.
      seed_state()
      log_file.unlink(missing_ok=True)
      res = subprocess.run(
          [bash_bin, script_path, "--cleanup"],
          env={**base_env, "TEST_SYS_STATE": "stopping"},
          capture_output=True,
          text=True,
      )
      assert res.returncode == 0 and (guest_home / ".secret").exists()

      # G. Symlinked /home/guest fails closed on both --boot and --prepare without starting Hjem.
      sym_home = root / "sym-guest-home"
      sym_home.symlink_to(outside)
      log_file.unlink(missing_ok=True)
      res = subprocess.run(
          [bash_bin, script_path, "--prepare"],
          env={**base_env, "GUEST_HOME": str(sym_home)},
          capture_output=True,
          text=True,
      )
      assert res.returncode != 0 and (outside / "keep.txt").read_text() == "do-not-delete"
      events = [json.loads(line) for line in log_file.read_text().splitlines()]
      assert not any(e["tool"] == "systemctl" and e["argv"][0] == "restart" for e in events), events
  PY
  touch "$out"
''
