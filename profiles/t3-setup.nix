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
      local target="$1" transform="$2"
      shift 2
      local target_dir="" temporary=""
      local -a input=()
      local source='{}'
      target_dir="$(dirname "$target")"

      if test -e "$target" || test -L "$target"; then
        if ! test -f "$target" || test -L "$target" || ! test -O "$target"; then
          printf 'T3 JSON target %s must be an owned regular file, never a symlink.\n' "$target" >&2
          return 1
        fi
        source='if length == 1 and (.[0] | type == "object") then .[0]
                else error("expected exactly one settings object") end'
        input=("$target")
      else
        input=(--null-input)
      fi

      temporary="$(mktemp "$target_dir/.''${target##*/}.XXXXXX")"
      if ! jq -es "$@" "$source | $transform" "''${input[@]}" >"$temporary" \
        || ! chmod 0600 "$temporary" || ! mv -fT "$temporary" "$target"; then
        rm -f "$temporary"
        return 1
      fi
    }
  '';

  # Reconcile T3's mutable settings.json and desktop-settings.json across hosts:
  # own the userdata directory creation, checked JSON writer, retired .providers
  # cleanup, provider executable pinning, and host-specific desktop policy in one place.
  mkPrepareRuntimeScript =
    {
      name,
      codexPackage,
      antigravityPackage,
      claudeCodePackage,
      desktopSettingsOverlay ? { },
      topLevelOverlay ? { },
      codexConfigOverlay ? { },
      replaceInstances ? false,
    }:
    let
      desktopSettings = {
        serverExposureMode = "local-only";
        tailscaleServeEnabled = false;
      }
      // desktopSettingsOverlay;
      jqProgram = ''
        def as_obj: if type == "object" then . else {} end;
        def reconcile_instance($driver; $bin; $overlay):
          ((. | as_obj | select(.driver == $driver)) // {})
          | .driver = $driver
          | .enabled = true
          | .config = ((.config | as_obj) | del(.enabled) | .binaryPath = $bin | . * $overlay);
        del(.providers)
        * ({ enableProviderUpdateChecks: false } + $top_overlay)
        | .providerInstances = (
            (if $replace_instances then {} else (.providerInstances | as_obj) end)
            + {
              codex: (.providerInstances | as_obj | .codex | reconcile_instance("codex"; $codex; $codex_overlay)),
              antigravity: (.providerInstances | as_obj | .antigravity | reconcile_instance("antigravity"; $agy; {})),
              claudeAgent: (.providerInstances | as_obj | .claudeAgent | reconcile_instance("claudeAgent"; $claude; {}))
            }
          )
      '';
      allArgs = [
        jqProgram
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
      ];
    in
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [
        pkgs.coreutils
        pkgs.jq
      ];
      text = ''
        settings_dir=${lib.escapeShellArg "${t3State}/userdata"}
        if test -L "$settings_dir"; then
          printf 'T3 userdata directory %s must not be a symlink.\n' "$settings_dir" >&2
          exit 1
        fi
        install -d -m 0700 "$settings_dir"
        ${writeCheckedJsonFile}

        # jq --arg names ($codex, $agy, $claude, etc.) are intentionally single-quoted.
        # shellcheck disable=SC2016
        write_checked_json_file "$settings_dir/settings.json" \
          ${lib.concatMapStringsSep " \\\n  " lib.escapeShellArg allArgs}

        # shellcheck disable=SC2016
        write_checked_json_file "$settings_dir/desktop-settings.json" \
          '. * $desktop_overlay' \
          --argjson desktop_overlay ${lib.escapeShellArg (builtins.toJSON desktopSettings)}
      '';
    };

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
    mkPrepareRuntimeScript
    shell
    ;
  packages = [
    hostSetupT3Link
    hostSetupT3Connect
  ];
  sessionVariables.T3CODE_CLOUDFLARED_PATH = cloudflaredPath;
}
