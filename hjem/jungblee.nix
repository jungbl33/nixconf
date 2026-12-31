# Jungblee's personal Hjem layer: identity, SSH signing/forwarding, AI agent
# policies, GitHub CLI setup, and mutable Zed language-settings reconciliation.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  stableAgentSocket = "${config.directory}/.ssh/auth_sock";

  hostSetupGh = pkgs.writeShellApplication {
    name = "host-setup-gh";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gh
    ];
    text = builtins.readFile ../home/apps/host-setup-gh.sh;
  };

  # Shared AIS club NixOS compute host (14c/28t Xeon, 31 GiB RAM, 3 wheel users).
  # Never forward the operator's SSH agent to a multi-admin shared host, and keep
  # remote builds on-demand and core-capped without modifying grimoire's NixOS config.
  grimoireBuild = pkgs.writeShellApplication {
    name = "grimoire-build";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.openssh
    ];
    text = builtins.readFile ../home/grimoire-build.sh;
  };

  zedBaseSettings =
    (pkgs.formats.json { }).generate "zed-base-settings.json"
      config.programs.zed-sync.settings;

  # Reconcile Zed's mutable JSONC settings.json while preserving local
  # overrides (such as Zed Remote experiments or editor-managed keys).
  zedSettingsSync = pkgs.writeShellApplication {
    name = "hjem-zed-settings-sync";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 - \
        ${lib.escapeShellArg "${config.xdg.config.directory}/zed/settings.json"} \
        ${lib.escapeShellArg (toString zedBaseSettings)} <<'PY'
      import json
      import os
      import sys
      import tempfile
      from pathlib import Path


      def strip_jsonc(text: str) -> str:
          out: list[str] = []
          i, n = 0, len(text)
          in_str = False
          while i < n:
              ch = text[i]
              if in_str:
                  out.append(ch)
                  if ch == "\\" and i + 1 < n:
                      out.append(text[i + 1])
                      i += 2
                      continue
                  if ch == '"':
                      in_str = False
                  i += 1
                  continue
              if ch == '"':
                  in_str = True
                  out.append(ch)
                  i += 1
              elif ch == "/" and i + 1 < n and text[i + 1] == "/":
                  i += 2
                  while i < n and text[i] != "\n":
                      i += 1
              elif ch == "/" and i + 1 < n and text[i + 1] == "*":
                  i += 2
                  while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                      i += 1
                  i += 2
              else:
                  out.append(ch)
                  i += 1
          # Strip trailing commas before '}' or ']' outside strings.
          cleaned = "".join(out)
          res: list[str] = []
          i, n = 0, len(cleaned)
          in_str = False
          while i < n:
              ch = cleaned[i]
              if in_str:
                  res.append(ch)
                  if ch == "\\" and i + 1 < n:
                      res.append(cleaned[i + 1])
                      i += 2
                      continue
                  if ch == '"':
                      in_str = False
                  i += 1
                  continue
              if ch == '"':
                  in_str = True
                  res.append(ch)
                  i += 1
              elif ch == ",":
                  j = i + 1
                  while j < n and cleaned[j] in " \t\r\n":
                      j += 1
                  if j < n and cleaned[j] in "}]":
                      i += 1
                      continue
                  res.append(ch)
                  i += 1
              else:
                  res.append(ch)
                  i += 1
          return "".join(res)


      def deep_merge(existing: object, overlay: object) -> object:
          if isinstance(existing, dict) and isinstance(overlay, dict):
              merged = dict(existing)
              for key, val in overlay.items():
                  merged[key] = deep_merge(merged[key], val) if key in merged else val
              return merged
          return overlay


      target = Path(sys.argv[1])
      overlay = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8"))
      target.parent.mkdir(parents=True, exist_ok=True)
      if target.is_symlink():
          sys.stderr.write(f"hjem-zed-settings-sync: refusing to overwrite symlink {target}\n")
          sys.exit(1)

      if target.exists():
          existing = json.loads(strip_jsonc(target.read_text(encoding="utf-8")))
          if not isinstance(existing, dict):
              sys.stderr.write(f"hjem-zed-settings-sync: expected JSON object in {target}\n")
              sys.exit(1)
          merged = deep_merge(existing, overlay)
      else:
          merged = overlay

      fd, tmp_name = tempfile.mkstemp(prefix=".settings.json.", dir=target.parent)
      try:
          with os.fdopen(fd, "w", encoding="utf-8") as fh:
              json.dump(merged, fh, indent=2)
              fh.write("\n")
          os.chmod(tmp_name, 0o600)
          os.replace(tmp_name, target)
      except BaseException:
          try:
              os.unlink(tmp_name)
          except OSError:
              pass
          raise
      PY
    '';
  };
in
{
  imports = [ ./base.nix ];

  options.programs.zed-sync = {
    enable = lib.mkEnableOption "Reconciling declarative Zed settings into mutable settings.json" // {
      default = true;
    };
    settings = lib.mkOption {
      type = (pkgs.formats.json { }).type;
      default = { };
      description = "Declarative Zed settings merged into ~/.config/zed/settings.json.";
    };
  };

  config = {
    programs.zed-sync.settings = import ../home/apps/zed/base-settings.nix;

    packages = [
      pkgs.gh
      # Jujutsu invokes the Watchman CLI for large working-copy snapshots.
      pkgs.watchman
      grimoireBuild
      hostSetupGh
    ];

    files = {
      ".claude/CLAUDE.md".source = ../home/agent-reply-policy.md;
      ".codex/AGENTS.md".source = ../home/agent-reply-policy.md;
      ".gemini/AGENTS.md".source = ../home/agent-reply-policy.md;

      ".ssh/config".text = lib.mkOrder 200 ''
        Host grimoire
          HostName grimoire.tail6e4506.ts.net
          User jungblee
          ForwardAgent no
          ConnectTimeout 10
          ServerAliveInterval 15
          ServerAliveCountMax 3
      '';

      ".ssh/rc".text = ''
        if [ -n "$SSH_AUTH_SOCK" ] && [ -S "$SSH_AUTH_SOCK" ]; then
          umask 077
          ln -sfn -- "$SSH_AUTH_SOCK" "${stableAgentSocket}"
        fi
      '';

      # Order 500 stays after base.nix's interactive/env guard (200) and before
      # its exec-to-Nushell trampoline (900).
      ".bashrc".text = lib.mkOrder 500 ''
        # A local graphical agent must remain untouched. Remote shells follow the
        # forwarded agent from the most recent SSH login instead.
        if [[ -n "''${SSH_CONNECTION-}" && -S "''${SSH_AUTH_SOCK-}" && -S "${stableAgentSocket}" ]]; then
          export SSH_AUTH_SOCK="${stableAgentSocket}"
        fi
      '';
    };

    xdg.config.files = {
      "jj/conf.d/10-identity.toml".source = ../home/apps/jj-identity.toml;
      "jj/conf.d/20-signing.toml".source = ../home/apps/jj-signing.toml;
    };

    # Reconciles on user-manager start and whenever declared Zed settings
    # change (restartTriggers). Under lingering user managers, run
    # `systemctl --user restart zed-settings-sync` to reassert unchanged keys
    # immediately after manual edits.
    systemd.services.zed-settings-sync = lib.mkIf config.programs.zed-sync.enable {
      description = "Reconcile declarative Zed base settings into mutable settings.json";
      wantedBy = [ "default.target" ];
      restartTriggers = [ zedBaseSettings ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe zedSettingsSync;
      };
    };
  };
}
