{
  lib,
  pkgs,
  t3CodePackage,
  t3State,
  listenPort,
  hostName,
  userName,
}:
let
  t3Executable = lib.getExe t3CodePackage;
  cloudflaredPath = lib.getExe pkgs.cloudflared;
  domainSuffix = "tailscale.jungbl33.com";
  hostDomain = "${hostName}.${domainSuffix}";
  fleetHosts = [
    "orion"
    "neumann"
    "torvalds"
    "turing"
  ];
  peers =
    assert builtins.elem hostName fleetHosts;
    builtins.filter (h: h != hostName) fleetHosts;

  caddyVirtualHosts = {
    "t3.${hostDomain}" = {
      useACMEHost = hostDomain;
      extraConfig = ''
        reverse_proxy http://127.0.0.1:${toString listenPort}
      '';
    };
  };

  # T3's worktree setup runner sends a POSIX completion sentinel to its PTY.
  # User interactive rc hooks (e.g., exec nu) break that sentinel; keep T3's shell in Bash.
  shell = pkgs.writeShellScriptBin "bash" ''
    exec ${lib.getExe pkgs.bashInteractive} --norc "$@"
  '';

  mkClosedPortAssertion = config: message: {
    assertion = builtins.all (
      scope:
      !(builtins.elem listenPort (scope.allowedTCPPorts or [ ]))
      && !(builtins.any (range: range.from <= listenPort && listenPort <= range.to) (
        scope.allowedTCPPortRanges or [ ]
      ))
    ) ([ config.networking.firewall ] ++ builtins.attrValues config.networking.firewall.interfaces);
    inherit message;
  };

  writeCheckedJsonFile = ''
    write_checked_json_file() {
      local target="$1"
      shift
      local target_dir="" temporary=""
      local -a input
      target_dir="$(dirname "$target")"

      if test -e "$target" || test -L "$target"; then
        if ! test -f "$target" || test -L "$target" || ! test -O "$target"; then
          printf 'T3 JSON target %s must be an owned regular file, never a symlink.\n' "$target" >&2
          return 1
        fi
        jq -e 'type == "object"' "$target" >/dev/null
        input=("$target")
      else
        input=(--null-input)
      fi

      temporary="$(mktemp "$target_dir/.''${target##*/}.XXXXXX")"
      if ! jq "$@" "''${input[@]}" >"$temporary" || ! chmod 0600 "$temporary" || ! mv -f "$temporary" "$target"; then
        rm -f "$temporary"
        return 1
      fi
    }
  '';

  # Reconcile T3's mutable settings.json across all hosts: remove retired
  # top-level .providers keys, disable provider update checks, and pin the three
  # fleet provider executables while preserving unrelated user preferences.
  mkReconcileProviderSettingsCmd =
    {
      settingsVar,
      codexPackage,
      antigravityPackage,
      claudeCodePackage,
      topLevelOverlay ? { },
      codexConfigOverlay ? { },
      replaceInstances ? false,
    }:
    let
      jqProgram = ''
        ((. // {}) | del(.providers))
        * ({ enableProviderUpdateChecks: false } + $top_overlay)
        | .providerInstances = (
            (if $replace_instances then {} else (.providerInstances // {}) end)
            * {
              codex: (
                ((.providerInstances.codex | select(.driver == "codex")) // {})
                | .driver = "codex"
                | .enabled = true
                | .config |= ((. // {}) | del(.enabled) | .binaryPath = $codex | . * $codex_overlay)
              ),
              antigravity: (
                ((.providerInstances.antigravity | select(.driver == "antigravity")) // {})
                | .driver = "antigravity"
                | .enabled = true
                | .config |= ((. // {}) | del(.enabled) | .binaryPath = $agy)
              ),
              claudeAgent: (
                ((.providerInstances.claudeAgent | select(.driver == "claudeAgent")) // {})
                | .driver = "claudeAgent"
                | .enabled = true
                | .config |= ((. // {}) | del(.enabled) | .binaryPath = $claude)
              )
            }
          )
      '';
      allArgs = [
        "--arg"
        "codex"
        (lib.getExe codexPackage)
        "--arg"
        "agy"
        (lib.getExe antigravityPackage)
        "--arg"
        "claude"
        (lib.getExe claudeCodePackage)
        "--argjson"
        "top_overlay"
        (builtins.toJSON topLevelOverlay)
        "--argjson"
        "codex_overlay"
        (builtins.toJSON codexConfigOverlay)
        "--argjson"
        "replace_instances"
        (builtins.toJSON replaceInstances)
        jqProgram
      ];
    in
    ''
      # jq --arg names ($codex, $agy, $claude, etc.) are intentionally single-quoted.
      # shellcheck disable=SC2016
      write_checked_json_file "${settingsVar}" \
        ${lib.concatMapStringsSep " \\\n  " lib.escapeShellArg allArgs}
    '';

  hostSetupT3Link = pkgs.writeShellApplication {
    name = "host-setup-t3-link";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.iproute2
      pkgs.jq
      pkgs.openssh
      pkgs.systemd
    ];
    runtimeEnv = {
      T3_BIN = t3Executable;
      T3_STATE = t3State;
      LOCAL_PORT = toString listenPort;
      HOST_NAME = hostName;
      DOMAIN_SUFFIX = domainSuffix;
      PEERS = lib.concatStringsSep " " peers;
      USER_NAME = userName;
    };
    text = builtins.readFile ./host-setup-t3-link.sh;
  };

  hostSetupT3Connect = pkgs.writeShellApplication {
    name = "host-setup-t3-connect";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.systemd
    ];
    runtimeEnv = {
      T3_BIN = t3Executable;
      T3_STATE = t3State;
      T3CODE_CLOUDFLARED_PATH = cloudflaredPath;
      HOST_NAME = hostName;
      USER_NAME = userName;
    };
    text = builtins.readFile ./host-setup-t3-connect.sh;
  };
in
{
  inherit
    caddyVirtualHosts
    cloudflaredPath
    mkClosedPortAssertion
    mkReconcileProviderSettingsCmd
    shell
    writeCheckedJsonFile
    ;
  packages = [
    hostSetupT3Link
    hostSetupT3Connect
  ];
  sessionVariables.T3CODE_CLOUDFLARED_PATH = cloudflaredPath;
}
