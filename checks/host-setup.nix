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
    assert builtins.all (hostName: hasCmd hostName "host-setup-onepassword") (builtins.attrNames hosts);
    assert builtins.all (hostName: hasCmd hostName "host-setup-ai") (builtins.attrNames hosts);
    assert builtins.all (hostName: hasCmd hostName "host-setup-gh") (builtins.attrNames hosts);
    assert builtins.all (hostName: hasCmd hostName "host-setup-grok-bot") (builtins.attrNames hosts);
    assert !hasCmd "orion" "host-setup-gui-apps";
    assert hasCmd "neumann" "host-setup-gui-apps";
    assert hasCmd "torvalds" "host-setup-gui-apps";
    assert hasCmd "turing" "host-setup-gui-apps";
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

  homePackage =
    host: name:
    lib.findFirst (pkg: lib.getName pkg == name) (throw "Missing ${name} for host-setup probes")
      host.config.home-manager.users.jungblee.home.packages;

  mockOpStub = pkgs.writeShellScriptBin "op" ''
    if [ "''${1:-}" = "account" ]; then
      printf '[{"shorthand":"-","url":"https://my.1password.com","email":"test@example.com"}]\n'
      exit 0
    fi
    exit 1
  '';

  torvaldsSubcommands = lib.sort builtins.lessThan (
    builtins.filter (name: name != "host-setup") hostSetupNamesByHost.torvalds
  );
  firstCmd = builtins.head torvaldsSubcommands;
  firstShort = lib.removePrefix "host-setup-" firstCmd;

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
in
assert hostAssertions;
pkgs.runCommand "host-setup-contract"
  {
    nativeBuildInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.python3
    ];
    PROBE_BINS = builtins.toJSON (
      lib.mapAttrs (_: pkg: "${lib.getBin pkg}/bin") {
        inherit (torvalds.pkgs) tailscale openssh fprintd;
        inherit (neumann.pkgs) flatpak;
        inherit (orion.pkgs) _1password-cli systemd;
        claude = homePackage torvalds "claude-code";
        t3 = homePackage orion "t3code";
      }
    );
    ORION_HOME = orion.config.home-manager.users.jungblee.home.homeDirectory;
  }
  ''
    ${lib.concatMapStringsSep "\n" mkHostCheck [
      "orion"
      "neumann"
      "torvalds"
      "turing"
    ]}

    TORVALDS_BIN="${hostBins.torvalds}/bin" \
    ORION_BIN="${hostBins.orion}/bin" \
    NEUMANN_BIN="${hostBins.neumann}/bin" \
    FIRST_CMD=${lib.escapeShellArg firstCmd} \
    FIRST_SHORT=${lib.escapeShellArg firstShort} \
    EXPECTED_SIGNING_KEY=${lib.escapeShellArg torvalds.config.home-manager.users.jungblee.programs.jujutsu.settings.signing.key} \
    MOCK_SSH_AGENT_PY=${lib.escapeShellArg "${./mock-ssh-agent.py}"} \
    MOCK_OP_BIN="${mockOpStub}/bin" \
    RUNTIME_SHELL=${lib.escapeShellArg pkgs.runtimeShell} \
      ${lib.getExe pkgs.bash} ${./host-setup-test.sh}

    touch "$out"
  ''
