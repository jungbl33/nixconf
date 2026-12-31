{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Reconcile Obsidian's mutable obsidian.json to keep CLI enabled and
  # auto-updates disabled while preserving user-managed vaults.
  obsidianSettingsSync = pkgs.writeShellApplication {
    name = "hjem-obsidian-settings-sync";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 - ${lib.escapeShellArg "${config.xdg.config.directory}/obsidian/obsidian.json"} <<'PY'
      import json
      import os
      import sys
      import tempfile
      from pathlib import Path

      target = Path(sys.argv[1])
      target.parent.mkdir(parents=True, exist_ok=True)
      if target.is_symlink():
          sys.stderr.write(f"hjem-obsidian-settings-sync: refusing to overwrite symlink {target}\n")
          sys.exit(1)

      if target.exists():
          data = json.loads(target.read_text(encoding="utf-8"))
          if not isinstance(data, dict):
              sys.stderr.write(f"hjem-obsidian-settings-sync: expected JSON object in {target}\n")
              sys.exit(1)
      else:
          data = {}

      data["updateDisabled"] = True
      data["cli"] = True

      fd, tmp_name = tempfile.mkstemp(prefix=".obsidian.json.", dir=target.parent)
      try:
          with os.fdopen(fd, "w", encoding="utf-8") as fh:
              json.dump(data, fh, indent=2)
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
  imports = [
    ./desktop/noctalia.nix
    ./desktop/niri.nix
    ./apps/ghostty.nix
    ./apps/luciole.nix
    ./desktop/toolkits.nix
    ./apps/btop.nix
    ./apps/starship.nix
    ./apps/helix/desktop.nix
    ./apps/mail.nix
    ./apps/vesktop.nix
    # Small installation-only choices remain visible in this manifest.
    (
      {
        pkgs,
        t3CodeDesktopPackage,
        ...
      }:
      {
        packages = with pkgs; [
          # T3 Code desktop client; t3-workstation-prepare-runtime disables Local environment.
          t3CodeDesktopPackage
          obsidian
          # Ritchie game-streaming client, alongside the shared SDL3 FreeRDP client.
          moonlight-qt
          beeper
          telegram-desktop
          mission-center
          protonplus
          resources
          pwvucontrol
          p7zip
        ];
      }
    )
    ./apps/zed/desktop.nix
    ./desktop/remote-access.nix
  ];

  systemd.services.obsidian-settings-sync = {
    description = "Ensure Obsidian CLI and updateDisabled flags in mutable obsidian.json";
    wantedBy = [ "default.target" ];
    restartTriggers = [ obsidianSettingsSync ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = lib.getExe obsidianSettingsSync;
    };
  };
}
