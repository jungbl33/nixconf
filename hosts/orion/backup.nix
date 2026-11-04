{
  lib,
  pkgs,
  ...
}:
let
  secretsDir = "/var/lib/orion-backup-secrets";
  repositoryFile = "${secretsDir}/repository";
  passwordFile = "${secretsDir}/repo-password";
  stagingDir = "/var/tmp/orion-backup-sqlite";
  rmBin = lib.getExe' pkgs.coreutils "rm";

  orionBackupPrepare = pkgs.writeShellApplication {
    name = "orion-backup-prepare";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.sqlite
      pkgs.util-linux
    ];
    runtimeEnv.defaultStagingDir = stagingDir;
    text = builtins.readFile ./orion-backup-prepare.sh;
  };

  hostSetupBackup = pkgs.writeShellApplication {
    name = "host-setup-backup";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.restic
      pkgs.systemd
    ];
    text = builtins.readFile ./host-setup-backup.sh;
  };
in
{
  systemd.tmpfiles.rules = [
    "d ${secretsDir} 0700 root root -"
  ];

  # Daily encrypted backup of Orion's irreplaceable state (SQLite snapshots,
  # remote-less T3 projects, attachments, bot-bus docs, skills, toolbox) to
  # Vega's append-only Tailscale Restic REST server. Credentials and caches
  # are strictly excluded. Runs at 03:30 KST ahead of Orion's 04:00 flake
  # update and Vega's 04:30 morning build.
  services.restic.backups.orion-to-vega = {
    inherit repositoryFile passwordFile;
    initialize = true;
    timerConfig = {
      OnCalendar = "*-*-* 03:30:00";
      Persistent = true;
    };
    extraBackupArgs = [
      "--one-file-system"
      "--exclude-caches"
      "--tag=orion"
      "--tag=daily"
    ];

    paths = [
      stagingDir
      "/home/jungblee/.local/state/t3code/orion/userdata/attachments"
      "/home/jungblee/.local/state/t3code/orion/userdata/settings.json"
      "/home/jungblee/.local/state/t3code/orion/userdata/keybindings.json"
      "/home/jungblee/.local/state/t3code/orion/userdata/client-settings.json"
      "/home/jungblee/.local/state/t3code/orion/userdata/desktop-settings.json"
      "/home/jungblee/.local/state/t3code/orion/projects"
      "/home/jungblee/.local/state/bot-bus/cases.md"
      "/home/jungblee/.local/state/bot-bus/design"
      "/home/jungblee/.local/state/codex/t3-orion/skills"
      "/home/jungblee/Projects/toolbox"
    ];

    exclude = [
      "**/__pycache__"
      "**/.venv"
      "**/node_modules"
      "**/target"
      "**/.direnv"
      "**/.cache"
      "**/telegram.token"
      "**/protected-keys"
      "**/secrets"
      "**/*.age"
      "**/.env"
      "**/.env.*"
      "**/*.sqlite-wal"
      "**/*.sqlite-shm"
    ];

    backupPrepareCommand = ''
      #!${pkgs.runtimeShell}
      exec ${lib.getExe orionBackupPrepare}
    '';

    backupCleanupCommand = ''
      #!${pkgs.runtimeShell}
      ${rmBin} -rf -- "${stagingDir}"
    '';
  };

  systemd.services.restic-backups-orion-to-vega = {
    after = [
      "network-online.target"
      "tailscaled.service"
    ];
    unitConfig.ConditionPathExists = [
      repositoryFile
      passwordFile
    ];
    serviceConfig = {
      Nice = 10;
      IOSchedulingClass = "idle";
    };
  };

  environment.systemPackages = [
    hostSetupBackup
  ];
}
