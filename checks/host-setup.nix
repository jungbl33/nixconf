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
    assert
      hostSetupPkgOutPath "neumann" "host-setup-onepassword"
      == hostSetupPkgOutPath "torvalds" "host-setup-onepassword";
    assert
      hostSetupPkgOutPath "turing" "host-setup-onepassword"
      == hostSetupPkgOutPath "torvalds" "host-setup-onepassword";
    assert
      hostSetupPkgOutPath "orion" "host-setup-grok-bot"
      != hostSetupPkgOutPath "torvalds" "host-setup-grok-bot";
    assert
      hostSetupPkgOutPath "neumann" "host-setup-grok-bot"
      == hostSetupPkgOutPath "torvalds" "host-setup-grok-bot";
    assert
      hostSetupPkgOutPath "turing" "host-setup-grok-bot"
      == hostSetupPkgOutPath "torvalds" "host-setup-grok-bot";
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

  mkHostCheck =
    hostName:
    let
      setupPkgs = hostSetupPkgsByHost.${hostName};
      setupNames = hostSetupNamesByHost.${hostName};
      subcommands = builtins.filter (name: name != "host-setup") setupNames;
      firstCmd = builtins.head subcommands;
      firstShort = lib.removePrefix "host-setup-" firstCmd;
      hostBin = pkgs.symlinkJoin {
        name = "${hostName}-host-setup-bin";
        paths = setupPkgs;
      };
    in
    ''
      (
        set -euo pipefail
        export HOME="$PWD/home-${hostName}"
        mkdir -p "$HOME"
        export PATH="${hostBin}/bin"

        list_out="$(host-setup)"
        help_out="$(host-setup --help)"
        list_sub_out="$(host-setup list)"
        help_sub_out="$(host-setup help)"

        test "$help_out" = "$list_out"
        test "$list_sub_out" = "$list_out"
        test "$help_sub_out" = "$help_out"

        ${lib.concatMapStringsSep "\n" (cmdName: ''
          ${pkgs.gnugrep}/bin/grep -qE '(^|[[:space:]])${lib.escapeShellArg cmdName}([[:space:]]|$)' <<<"$list_out"
          if ${pkgs.gnugrep}/bin/grep -qF "(no description)" <<<"$(${pkgs.gnugrep}/bin/grep -F ${lib.escapeShellArg cmdName} <<<"$list_out")"; then
            echo "${hostName}: missing # host-setup description for ${cmdName}" >&2
            exit 1
          fi
          host-setup ${lib.escapeShellArg (lib.removePrefix "host-setup-" cmdName)} --help >/dev/null
        '') subcommands}

        ${lib.escapeShellArg firstCmd} --help >/dev/null
        host-setup ${lib.escapeShellArg firstCmd} --help >/dev/null
        host-setup help ${lib.escapeShellArg firstShort} >/dev/null
        help_flag_out="$(host-setup help --help)"
        test "$help_flag_out" = "$help_out"

        if host-setup nonexistent-command >/dev/null 2>&1; then
          echo "${hostName}: host-setup accepted nonexistent-command" >&2
          exit 1
        fi

        if host-setup-tailscale --bogus-flag >/dev/null 2>&1; then
          echo "${hostName}: host-setup-tailscale accepted --bogus-flag" >&2
          exit 1
        else
          rc=$?
          test "$rc" -eq 2
        fi
        for setup_cmd in host-setup-onepassword host-setup-ai host-setup-gh host-setup-grok-bot; do
          if "$setup_cmd" --bogus-flag >/dev/null 2>&1; then
            echo "${hostName}: $setup_cmd accepted --bogus-flag" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 2
          fi
        done
        if host-setup-ai --agy --bogus-flag >/dev/null 2>&1; then
          echo "${hostName}: host-setup-ai --agy accepted --bogus-flag" >&2
          exit 1
        else
          rc=$?
          test "$rc" -eq 2
        fi
        if HOME="$PWD/empty-gh-${hostName}" host-setup-gh --status >/dev/null 2>&1; then
          echo "${hostName}: host-setup-gh --status succeeded on empty HOME" >&2
          exit 1
        else
          rc=$?
          test "$rc" -eq 1
        fi
        ${lib.optionalString (hostName != "orion") ''
          if host-setup-gui-apps --bogus-flag >/dev/null 2>&1; then
            echo "${hostName}: host-setup-gui-apps accepted --bogus-flag" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 2
          fi
        ''}
        if host-setup status --bogus >/dev/null 2>&1; then
          echo "${hostName}: host-setup status accepted --bogus" >&2
          exit 1
        else
          rc=$?
          test "$rc" -eq 2
        fi
        ${lib.optionalString (hostName == "torvalds") ''
          if host-setup-fingerprint --status --bogus >/dev/null 2>&1; then
            echo "${hostName}: host-setup-fingerprint accepted --bogus" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 2
          fi
          if host-setup-onepassword --status >/dev/null 2>&1; then
            echo "${hostName}: host-setup-onepassword --status succeeded on empty HOME" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 1
          fi

          grok_home="$PWD/grok-${hostName}"
          ${pkgs.coreutils}/bin/mkdir -p "$grok_home/config/Grok Bot" "$grok_home/home/.grokbot"
          if HOME="$grok_home/home" XDG_CONFIG_HOME="$grok_home/config" host-setup-grok-bot --status >/dev/null 2>&1; then
            echo "${hostName}: host-setup-grok-bot --status succeeded on empty state" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 1
          fi
          printf '{"signedIn":true}\n' > "$grok_home/config/Grok Bot/desktop-status.json"
          printf '{"egressTunnelEnabled":false}\n' > "$grok_home/home/.grokbot/settings.json"
          HOME="$grok_home/home" XDG_CONFIG_HOME="$grok_home/config" host-setup-grok-bot --status >/dev/null
          printf '{"egressTunnelEnabled":true}\n' > "$grok_home/home/.grokbot/settings.json"
          if HOME="$grok_home/home" XDG_CONFIG_HOME="$grok_home/config" host-setup-grok-bot --status >/dev/null 2>&1; then
            echo "${hostName}: workstation host-setup-grok-bot --status accepted egressTunnelEnabled=true" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 1
          fi
          ${pkgs.coreutils}/bin/rm -rf "$grok_home"

          gui_home="$PWD/gui-${hostName}"
          ${pkgs.coreutils}/bin/mkdir -p "$gui_home/home" "$gui_home/config"
          if HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" host-setup-gui-apps --status >/dev/null 2>&1; then
            echo "${hostName}: host-setup-gui-apps --status succeeded on empty state" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 1
          fi
          ${pkgs.coreutils}/bin/mkdir -p \
            "$gui_home/config/t3code-v2" \
            "$gui_home/home/.zen" \
            "$gui_home/config/obsidian" \
            "$gui_home/config/Fastmail"
          HOME="$gui_home/home" XDG_CONFIG_HOME="$gui_home/config" host-setup-gui-apps --status >/dev/null
          ${pkgs.coreutils}/bin/rm -rf "$gui_home"
        ''}
        ${lib.optionalString (hostName == "orion") ''
          grok_home="$PWD/grok-${hostName}"
          ${pkgs.coreutils}/bin/mkdir -p "$grok_home/config/Grok Bot" "$grok_home/home/.grokbot"
          printf '{"signedIn":true}\n' > "$grok_home/config/Grok Bot/desktop-status.json"
          printf '{"egressTunnelEnabled":false}\n' > "$grok_home/home/.grokbot/settings.json"
          HOME="$grok_home/home" XDG_CONFIG_HOME="$grok_home/config" host-setup-grok-bot --status >/dev/null
          printf '{"egressTunnelEnabled":true}\n' > "$grok_home/home/.grokbot/settings.json"
          HOME="$grok_home/home" XDG_CONFIG_HOME="$grok_home/config" host-setup-grok-bot --status >/dev/null
          ${pkgs.coreutils}/bin/rm -rf "$grok_home"
        ''}

        # Test aggregate `host-setup status` / `host-setup --status` with isolated stubs.
        status_stub_dir="$PWD/status-stubs-${hostName}"
        ${pkgs.coreutils}/bin/mkdir -p "$status_stub_dir"
        printf '#!%s\n# host-setup: Alpha stub\n[ "$1" = "--status" ] && echo "alpha ok"\nexit 0\n' \
          ${lib.escapeShellArg pkgs.runtimeShell} > "$status_stub_dir/host-setup-alpha"
        printf '#!%s\n# host-setup: Beta stub\n[ "$1" = "--status" ] && echo "beta ok"\nexit 0\n' \
          ${lib.escapeShellArg pkgs.runtimeShell} > "$status_stub_dir/host-setup-beta"
        ${pkgs.coreutils}/bin/chmod +x "$status_stub_dir/host-setup-alpha" "$status_stub_dir/host-setup-beta"
        status_ok_out="$(PATH="$status_stub_dir" "${hostBin}/bin/host-setup" status)"
        status_flag_out="$(PATH="$status_stub_dir" "${hostBin}/bin/host-setup" --status)"
        test "$status_ok_out" = "$status_flag_out"
        ${pkgs.gnugrep}/bin/grep -Fq -- '[PASS] host-setup-alpha' <<<"$status_ok_out"
        ${pkgs.gnugrep}/bin/grep -Fq -- '[PASS] host-setup-beta' <<<"$status_ok_out"

        printf '#!%s\n# host-setup: Alpha failing stub\n[ "$1" = "--status" ] && echo "alpha missing"\nexit 1\n' \
          ${lib.escapeShellArg pkgs.runtimeShell} > "$status_stub_dir/host-setup-alpha"
        ${pkgs.coreutils}/bin/chmod +x "$status_stub_dir/host-setup-alpha"
        if status_fail_out="$(PATH="$status_stub_dir" "${hostBin}/bin/host-setup" status)"; then
          echo "${hostName}: host-setup status succeeded with a failing stub" >&2
          exit 1
        fi
        ${pkgs.gnugrep}/bin/grep -Fq -- '[FAIL] host-setup-alpha' <<<"$status_fail_out"
        ${pkgs.gnugrep}/bin/grep -Fq -- '[PASS] host-setup-beta' <<<"$status_fail_out"
        ${pkgs.coreutils}/bin/rm -rf "$status_stub_dir"

        # Execute-only (0111) scripts on PATH must not abort `host-setup` under set -e.
        stub_dir="$PWD/unreadable-${hostName}"
        ${pkgs.coreutils}/bin/mkdir -p "$stub_dir"
        printf '#!/bin/sh\nexit 0\n' > "$stub_dir/host-setup-unreadable"
        ${pkgs.coreutils}/bin/chmod 0111 "$stub_dir/host-setup-unreadable"
        stub_out="$(PATH="$stub_dir:$PATH" host-setup)"
        ${pkgs.coreutils}/bin/chmod 0644 "$stub_dir/host-setup-unreadable"
        ${pkgs.coreutils}/bin/rm -rf "$stub_dir"
        ${pkgs.gnugrep}/bin/grep -qE 'host-setup-unreadable[[:space:]]+\(no description\)' <<<"$stub_out"
      )
    '';
in
assert hostAssertions;
pkgs.runCommand "host-setup-contract" { } ''
  ${lib.concatMapStringsSep "\n" mkHostCheck [
    "orion"
    "neumann"
    "torvalds"
    "turing"
  ]}
  touch "$out"
''
