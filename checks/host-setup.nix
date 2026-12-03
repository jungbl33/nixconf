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

  hostAssertions =
    assert builtins.all (hostName: hasCmd hostName "host-setup") (builtins.attrNames hosts);
    assert builtins.all (hostName: hasCmd hostName "host-setup-tailscale") (builtins.attrNames hosts);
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
    assert hasCmd "orion" "host-setup-onepassword";
    assert !hasCmd "neumann" "host-setup-onepassword";
    assert !hasCmd "torvalds" "host-setup-onepassword";
    assert !hasCmd "turing" "host-setup-onepassword";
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
        ${lib.optionalString (hostName == "orion") ''
          if host-setup-onepassword --bogus-flag >/dev/null 2>&1; then
            echo "${hostName}: host-setup-onepassword accepted --bogus-flag" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 2
          fi
        ''}
        ${lib.optionalString (hostName == "torvalds") ''
          if host-setup-fingerprint --status --bogus >/dev/null 2>&1; then
            echo "${hostName}: host-setup-fingerprint accepted --bogus" >&2
            exit 1
          else
            rc=$?
            test "$rc" -eq 2
          fi
        ''}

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
