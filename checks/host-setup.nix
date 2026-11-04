{
  pkgs,
  orion,
  neumann,
  torvalds,
  turing,
}:
let
  inherit (pkgs) lib;
  hosts = {
    inherit
      orion
      neumann
      torvalds
      turing
      ;
  };

  isHostSetupPkg =
    pkg:
    let
      name = if pkg ? pname || pkg ? name then lib.getName pkg else "";
    in
    name == "host-setup" || lib.hasPrefix "host-setup-" name;

  collectHostSetupPkgs =
    host:
    let
      sysPkgs = builtins.filter isHostSetupPkg host.config.environment.systemPackages;
      hmUsers = host.config.home-manager.users or { };
      hmPkgs =
        if hmUsers ? jungblee then builtins.filter isHostSetupPkg hmUsers.jungblee.home.packages else [ ];
    in
    sysPkgs ++ hmPkgs;

  hostSetupPkgsByHost = lib.mapAttrs (_: collectHostSetupPkgs) hosts;
  hostSetupNamesByHost = lib.mapAttrs (_: map lib.getName) hostSetupPkgsByHost;

  hasCmd = hostName: cmdName: builtins.elem cmdName hostSetupNamesByHost.${hostName};
  hostSetupPkgOutPath =
    hostName: cmdName:
    (lib.findFirst (
      p: (lib.getName p) == cmdName
    ) (throw "${hostName}: missing ${cmdName}") hostSetupPkgsByHost.${hostName}).outPath;

  hostAssertions =
    assert builtins.all (hostName: hasCmd hostName "host-setup") (builtins.attrNames hosts);
    assert builtins.all (hostName: hasCmd hostName "host-setup-tailscale") (builtins.attrNames hosts);
    assert builtins.all (hostName: hasCmd hostName "host-setup-onepassword") (builtins.attrNames hosts);
    assert builtins.all (hostName: hasCmd hostName "host-setup-ai") (builtins.attrNames hosts);
    assert builtins.all (hostName: hasCmd hostName "host-setup-gh") (builtins.attrNames hosts);
    assert builtins.all (hostName: hasCmd hostName "host-setup-grok-bot") (builtins.attrNames hosts);
    assert !hasCmd "orion" "host-setup-gui-apps";
    assert hasCmd "neumann" "host-setup-gui-apps";
    assert hasCmd "torvalds" "host-setup-gui-apps";
    assert hasCmd "turing" "host-setup-gui-apps";
    assert
      hostSetupPkgOutPath "orion" "host-setup-onepassword"
      != hostSetupPkgOutPath "torvalds" "host-setup-onepassword";
    assert hasCmd "torvalds" "host-setup-fingerprint";
    assert !hasCmd "orion" "host-setup-fingerprint";
    assert !hasCmd "neumann" "host-setup-fingerprint";
    assert !hasCmd "turing" "host-setup-fingerprint";
    assert hasCmd "neumann" "host-setup-sober";
    assert !hasCmd "orion" "host-setup-sober";
    assert !hasCmd "torvalds" "host-setup-sober";
    assert !hasCmd "turing" "host-setup-sober";
    assert hasCmd "orion" "host-setup-obsidian-sync";
    assert !hasCmd "neumann" "host-setup-obsidian-sync";
    assert !hasCmd "torvalds" "host-setup-obsidian-sync";
    assert !hasCmd "turing" "host-setup-obsidian-sync";
    assert hasCmd "orion" "host-setup-t3-pair";
    assert !hasCmd "neumann" "host-setup-t3-pair";
    assert !hasCmd "torvalds" "host-setup-t3-pair";
    assert !hasCmd "turing" "host-setup-t3-pair";
    true;

  hostBinFor =
    hostName:
    pkgs.symlinkJoin {
      name = "${hostName}-host-setup-bin";
      paths = hostSetupPkgsByHost.${hostName};
    };
  hostBins = lib.mapAttrs (hostName: _: hostBinFor hostName) hosts;

  mockSshAgentPy = pkgs.writeText "mock-ssh-agent.py" ''
    import base64
    import os
    import socket
    import struct
    import sys

    sock_path, ready_path, key_spec, comment, mode = sys.argv[1:6]
    _key_type, key_b64 = key_spec.split()[:2]
    blob = bytearray(base64.b64decode(key_b64))
    if mode == "mismatch":
        blob[-1] ^= 0x01
    blob_bytes = bytes(blob)
    comment_bytes = comment.encode("utf-8")

    def pack_str(data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + data

    def recv_exact(conn: socket.socket, n: int) -> bytes:
        buf = bytearray()
        while len(buf) < n:
            chunk = conn.recv(n - len(buf))
            if not chunk:
                return b""
            buf.extend(chunk)
        return bytes(buf)

    answer = pack_str(bytes([12]) + struct.pack(">I", 1) + pack_str(blob_bytes) + pack_str(comment_bytes))

    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(sock_path)
    srv.listen(8)
    with open(ready_path, "w", encoding="utf-8"):
        pass

    while True:
        conn, _ = srv.accept()
        with conn:
            while True:
                hdr = recv_exact(conn, 4)
                if not hdr:
                    break
                msg_len = struct.unpack(">I", hdr)[0]
                payload = recv_exact(conn, msg_len)
                if len(payload) < msg_len:
                    break
                if payload[:1] == b"\x0b":
                    conn.sendall(answer)
                else:
                    conn.sendall(pack_str(bytes([5])))
  '';

  mockOpStub = pkgs.writeShellScriptBin "op" ''
    if [ "''${1:-}" = "account" ]; then
      printf '[{"shorthand":"-","url":"https://my.1password.com","email":"test@example.com"}]\n'
      exit 0
    fi
    exit 1
  '';

  mkHostCheck =
    hostName:
    let
      setupNames = hostSetupNamesByHost.${hostName};
      subcommands = builtins.filter (name: name != "host-setup") setupNames;
      hostBin = hostBins.${hostName};
    in
    ''
      (
        set -euo pipefail
        export HOME="$PWD/home-${hostName}"
        mkdir -p "$HOME"
        export PATH="${hostBin}/bin"

        list_out="$(host-setup)"
        ${lib.concatMapStringsSep "\n" (cmdName: ''
          ${pkgs.gnugrep}/bin/grep -qE '(^|[[:space:]])${lib.escapeShellArg cmdName}([[:space:]]|$)' <<<"$list_out"
          if ${pkgs.gnugrep}/bin/grep -qF "(no description)" <<<"$(${pkgs.gnugrep}/bin/grep -F ${lib.escapeShellArg cmdName} <<<"$list_out")"; then
            echo "${hostName}: missing # host-setup description for ${cmdName}" >&2
            exit 1
          fi
          host-setup ${lib.escapeShellArg (lib.removePrefix "host-setup-" cmdName)} --help >/dev/null
        '') subcommands}
      )
    '';

  dispatcherCheck =
    let
      torvaldsSubcommands = builtins.filter (name: name != "host-setup") hostSetupNamesByHost.torvalds;
      firstCmd = builtins.head torvaldsSubcommands;
      firstShort = lib.removePrefix "host-setup-" firstCmd;
      torvaldsBin = hostBins.torvalds;
    in
    ''
      (
        set -euo pipefail
        export HOME="$PWD/home-dispatcher"
        ${pkgs.coreutils}/bin/mkdir -p "$HOME"
        export PATH="${torvaldsBin}/bin"

        list_out="$(host-setup)"
        help_out="$(host-setup --help)"
        list_sub_out="$(host-setup list)"
        help_sub_out="$(host-setup help)"

        test "$help_out" = "$list_out"
        test "$list_sub_out" = "$list_out"
        test "$help_sub_out" = "$help_out"

        ${lib.escapeShellArg firstCmd} --help >/dev/null
        host-setup ${lib.escapeShellArg firstCmd} --help >/dev/null
        host-setup help ${lib.escapeShellArg firstShort} >/dev/null
        help_flag_out="$(host-setup help --help)"
        test "$help_flag_out" = "$help_out"

        if host-setup nonexistent-command >/dev/null 2>&1; then
          echo "host-setup accepted nonexistent-command" >&2
          exit 1
        fi

        expect_exit 2 "host-setup status --bogus" host-setup status --bogus

        # Test aggregate `host-setup status` / `host-setup --status` with isolated stubs.
        status_stub_dir="$PWD/status-stubs"
        ${pkgs.coreutils}/bin/mkdir -p "$status_stub_dir"
        printf '#!%s\n# host-setup: Alpha stub\n[ "$1" = "--status" ] && echo "alpha ok"\nexit 0\n' \
          ${lib.escapeShellArg pkgs.runtimeShell} > "$status_stub_dir/host-setup-alpha"
        printf '#!%s\n# host-setup: Beta stub\n[ "$1" = "--status" ] && echo "beta ok"\nexit 0\n' \
          ${lib.escapeShellArg pkgs.runtimeShell} > "$status_stub_dir/host-setup-beta"
        ${pkgs.coreutils}/bin/chmod +x "$status_stub_dir/host-setup-alpha" "$status_stub_dir/host-setup-beta"
        status_ok_out="$(PATH="$status_stub_dir" "${torvaldsBin}/bin/host-setup" status)"
        status_flag_out="$(PATH="$status_stub_dir" "${torvaldsBin}/bin/host-setup" --status)"
        test "$status_ok_out" = "$status_flag_out"
        ${pkgs.gnugrep}/bin/grep -Fq -- '[PASS] host-setup-alpha' <<<"$status_ok_out"
        ${pkgs.gnugrep}/bin/grep -Fq -- '[PASS] host-setup-beta' <<<"$status_ok_out"

        printf '#!%s\n# host-setup: Alpha failing stub\n[ "$1" = "--status" ] && echo "alpha missing"\nexit 1\n' \
          ${lib.escapeShellArg pkgs.runtimeShell} > "$status_stub_dir/host-setup-alpha"
        ${pkgs.coreutils}/bin/chmod +x "$status_stub_dir/host-setup-alpha"
        if status_fail_out="$(PATH="$status_stub_dir" "${torvaldsBin}/bin/host-setup" status)"; then
          echo "host-setup status succeeded with a failing stub" >&2
          exit 1
        fi
        ${pkgs.gnugrep}/bin/grep -Fq -- '[FAIL] host-setup-alpha' <<<"$status_fail_out"
        ${pkgs.gnugrep}/bin/grep -Fq -- '[PASS] host-setup-beta' <<<"$status_fail_out"
        ${pkgs.coreutils}/bin/rm -rf "$status_stub_dir"

        # Execute-only (0111) scripts on PATH must not abort `host-setup` under set -e.
        stub_dir="$PWD/unreadable-stub"
        ${pkgs.coreutils}/bin/mkdir -p "$stub_dir"
        printf '#!/bin/sh\nexit 0\n' > "$stub_dir/host-setup-unreadable"
        ${pkgs.coreutils}/bin/chmod 0111 "$stub_dir/host-setup-unreadable"
        stub_out="$(PATH="$stub_dir:$PATH" host-setup)"
        ${pkgs.coreutils}/bin/chmod 0644 "$stub_dir/host-setup-unreadable"
        ${pkgs.coreutils}/bin/rm -rf "$stub_dir"
        ${pkgs.gnugrep}/bin/grep -qE 'host-setup-unreadable[[:space:]]+\(no description\)' <<<"$stub_out"
      )
    '';

  subcommandBehaviorCheck =
    let
      torvaldsBin = hostBins.torvalds;
      orionBin = hostBins.orion;
      neumannBin = hostBins.neumann;
    in
    ''
      (
        set -euo pipefail
        export HOME="$PWD/home-subcommands"
        ${pkgs.coreutils}/bin/mkdir -p "$HOME"
        export PATH="${torvaldsBin}/bin"

        for setup_cmd in \
          host-setup-tailscale \
          host-setup-onepassword \
          host-setup-ai \
          host-setup-gh \
          host-setup-grok-bot \
          host-setup-gui-apps; do
          expect_exit 2 "torvalds: $setup_cmd --bogus-flag" "$setup_cmd" --bogus-flag
        done

        expect_exit 2 "torvalds: host-setup-tailscale --status --force" \
          host-setup-tailscale --status --force
        expect_exit 2 "torvalds: host-setup-tailscale --status -- --qr" \
          host-setup-tailscale --status -- --qr
        expect_exit 2 "torvalds: host-setup-fingerprint --status --bogus" \
          host-setup-fingerprint --status --bogus
        expect_exit 2 "torvalds: host-setup-fingerprint --list --status" \
          host-setup-fingerprint --list --status
        expect_exit 2 "torvalds: host-setup-fingerprint --verify --force" \
          host-setup-fingerprint --verify --force
        expect_exit 2 "torvalds: host-setup-fingerprint -f (empty)" \
          host-setup-fingerprint -f ""
        expect_exit 2 "orion: host-setup-onepassword --bogus-flag" \
          "${orionBin}/bin/host-setup-onepassword" --bogus-flag
        expect_exit 2 "orion: host-setup-onepassword --status --force" \
          "${orionBin}/bin/host-setup-onepassword" --status --force
        expect_exit 2 "orion: host-setup-t3-pair --ttl 5m --status" \
          "${orionBin}/bin/host-setup-t3-pair" --ttl 5m --status
        expect_exit 2 "orion: host-setup-obsidian-sync --status --force" \
          "${orionBin}/bin/host-setup-obsidian-sync" --status --force
        expect_exit 2 "orion: host-setup-obsidian-sync --vault (empty)" \
          "${orionBin}/bin/host-setup-obsidian-sync" --vault ""
        expect_exit 2 "neumann: host-setup-sober --status --update" \
          "${neumannBin}/bin/host-setup-sober" --status --update
        expect_exit 2 "neumann: host-setup-sober --update --force" \
          "${neumannBin}/bin/host-setup-sober" --update --force

        agy_home="$PWD/agy-torvalds"
        ${pkgs.coreutils}/bin/mkdir -p "$agy_home/home" "$agy_home/bin"
        expect_exit 1 "torvalds: host-setup-ai --agy --status (unauthenticated)" \
          ${pkgs.coreutils}/bin/env HOME="$agy_home/home" host-setup-ai --agy --status
        printf '#!%s\n[ "$1" = "usage" ] && exit 0\nexit 1\n' \
          ${lib.escapeShellArg pkgs.runtimeShell} > "$agy_home/bin/agy"
        ${pkgs.coreutils}/bin/chmod +x "$agy_home/bin/agy"
        ${pkgs.coreutils}/bin/mkdir -p "$agy_home/home/.t3/userdata/providers/antigravity/inst1/antigravity-acp"
        printf 'tok\n' > "$agy_home/home/.t3/userdata/providers/antigravity/inst1/antigravity-acp/antigravity-oauth-token"
        HOME="$agy_home/home" PATH="$agy_home/bin:${torvaldsBin}/bin" \
          host-setup-ai --agy --status >/dev/null
        ${pkgs.coreutils}/bin/rm -rf "$agy_home"

        expect_exit 1 "host-setup-gh --status (empty HOME)" \
          ${pkgs.coreutils}/bin/env HOME="$PWD/empty-gh" host-setup-gh --status
        expect_exit 1 "torvalds: host-setup-onepassword --status (empty HOME)" \
          host-setup-onepassword --status

        expected_signing_key=${lib.escapeShellArg torvalds.config.home-manager.users.jungblee.programs.jujutsu.settings.signing.key}
        op_ws="$PWD/onepassword-torvalds"
        ${pkgs.coreutils}/bin/mkdir -p "$op_ws"

        run_onepassword_agent_case() {
          local case_dir="$op_ws/$1" mode="$2" expected_rc="$3" check_exposed="$4"
          local agent_pid="" actual=0 status_out=""
          (
            set -euo pipefail
            trap 'if [ -n "$agent_pid" ]; then kill "$agent_pid" 2>/dev/null || true; wait "$agent_pid" 2>/dev/null || true; fi' EXIT
            ${pkgs.coreutils}/bin/mkdir -p "$case_dir/home/.1password"
            ${pkgs.python3}/bin/python3 ${mockSshAgentPy} \
              "$case_dir/home/.1password/agent.sock" \
              "$case_dir/ready" \
              "$expected_signing_key" \
              "git signing key" \
              "$mode" &
            agent_pid=$!
            i=0
            while [ ! -f "$case_dir/ready" ]; do
              if ! kill -0 "$agent_pid" 2>/dev/null; then
                echo "mock ssh agent exited early for $mode" >&2
                exit 1
              fi
              i=$((i + 1))
              if [ "$i" -ge 100 ]; then
                echo "timed out waiting for mock ssh agent ($mode)" >&2
                exit 1
              fi
              ${pkgs.coreutils}/bin/sleep 0.05
            done
            status_out="$(HOME="$case_dir/home" PATH="${mockOpStub}/bin:${torvaldsBin}/bin" host-setup-onepassword --status 2>&1)" || actual=$?
            if [ "$actual" -ne "$expected_rc" ]; then
              echo "torvalds: host-setup-onepassword --status ($mode) expected exit $expected_rc, got $actual: $status_out" >&2
              exit 1
            fi
            if [ "$check_exposed" = "true" ]; then
              ${pkgs.gnugrep}/bin/grep -Fq -- 'JJ signing key:   exposed' <<<"$status_out"
            else
              ${pkgs.gnugrep}/bin/grep -Fq -- 'JJ signing key:   not exposed by 1Password agent' <<<"$status_out"
            fi
          )
        }

        run_onepassword_agent_case "exact" "exact" 0 "true"
        run_onepassword_agent_case "mismatch" "mismatch" 1 "false"
        ${pkgs.coreutils}/bin/rm -rf "$op_ws"

        grok_ws="$PWD/grok-torvalds"
        ${pkgs.coreutils}/bin/mkdir -p "$grok_ws/config/Grok Bot" "$grok_ws/home/.grokbot"
        expect_exit 1 "torvalds: host-setup-grok-bot --status (empty)" \
          ${pkgs.coreutils}/bin/env HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" host-setup-grok-bot --status
        printf '{"signedIn":true}\n' > "$grok_ws/config/Grok Bot/desktop-status.json"
        printf '{"egressTunnelEnabled":false}\n' > "$grok_ws/home/.grokbot/settings.json"
        HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" host-setup-grok-bot --status >/dev/null
        printf '{"egressTunnelEnabled":true}\n' > "$grok_ws/home/.grokbot/settings.json"
        expect_exit 1 "torvalds: host-setup-grok-bot --status (egressTunnelEnabled=true)" \
          ${pkgs.coreutils}/bin/env HOME="$grok_ws/home" XDG_CONFIG_HOME="$grok_ws/config" host-setup-grok-bot --status
        ${pkgs.coreutils}/bin/rm -rf "$grok_ws"

        grok_orion="$PWD/grok-orion"
        ${pkgs.coreutils}/bin/mkdir -p "$grok_orion/config/Grok Bot" "$grok_orion/home/.grokbot"
        printf '{"signedIn":true}\n' > "$grok_orion/config/Grok Bot/desktop-status.json"
        printf '{"egressTunnelEnabled":false}\n' > "$grok_orion/home/.grokbot/settings.json"
        HOME="$grok_orion/home" XDG_CONFIG_HOME="$grok_orion/config" "${orionBin}/bin/host-setup-grok-bot" --status >/dev/null
        printf '{"egressTunnelEnabled":true}\n' > "$grok_orion/home/.grokbot/settings.json"
        HOME="$grok_orion/home" XDG_CONFIG_HOME="$grok_orion/config" "${orionBin}/bin/host-setup-grok-bot" --status >/dev/null
        ${pkgs.coreutils}/bin/rm -rf "$grok_orion"

        gui_home="$PWD/gui-torvalds"
        ${pkgs.coreutils}/bin/mkdir -p "$gui_home/home" "$gui_home/config" "$gui_home/bin"
        expect_exit 1 "torvalds: host-setup-gui-apps --status (empty)" \
          ${pkgs.coreutils}/bin/env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" host-setup-gui-apps --status
        ${pkgs.coreutils}/bin/mkdir -p \
          "$gui_home/config/t3code-v2" \
          "$gui_home/config/zen" \
          "$gui_home/config/obsidian"
        HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" host-setup-gui-apps --status >/dev/null
        printf '#!%s\nexit 0\n' ${lib.escapeShellArg pkgs.runtimeShell} > "$gui_home/bin/fastmail"
        ${pkgs.coreutils}/bin/chmod +x "$gui_home/bin/fastmail"
        expect_exit 1 "torvalds: host-setup-gui-apps --status (fastmail installed, uninitialized)" \
          ${pkgs.coreutils}/bin/env HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" \
          PATH="$gui_home/bin:${torvaldsBin}/bin" host-setup-gui-apps --status
        ${pkgs.coreutils}/bin/mkdir -p "$gui_home/config/com.fastmail.Fastmail"
        HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" PATH="$gui_home/bin:${torvaldsBin}/bin" \
          host-setup-gui-apps --status >/dev/null
        HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" WAYLAND_DISPLAY="" DISPLAY="" \
          host-setup-gui-apps zen >/dev/null
        expect_exit 2 "torvalds: host-setup-gui-apps bogus-app" \
          host-setup-gui-apps bogus-app
        ${pkgs.coreutils}/bin/rm -rf "$gui_home"
      )
    '';
in
assert hostAssertions;
pkgs.runCommand "host-setup-contract" { } ''
  expect_exit() {
    local expected="$1" label="$2"
    shift 2
    local actual=0
    "$@" >/dev/null 2>&1 || actual=$?
    if [ "$actual" -ne "$expected" ]; then
      echo "$label: expected exit $expected, got $actual" >&2
      exit 1
    fi
  }
  ${lib.concatMapStringsSep "\n" mkHostCheck [
    "orion"
    "neumann"
    "torvalds"
    "turing"
  ]}
  ${dispatcherCheck}
  ${subcommandBehaviorCheck}
  touch "$out"
''
