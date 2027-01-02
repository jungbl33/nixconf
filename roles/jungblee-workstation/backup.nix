{
  userName,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  hostName = config.networking.hostName;
  homeDir = "/home/${userName}";
  secretsDir = "/var/lib/workstation-backup-secrets";
  repositoryFile = "${secretsDir}/repository";
  passwordFile = "${secretsDir}/repo-password";

  # Compact personal workstation directories. Common credential paths, shell
  # histories, Electron profiles, caches, build artifacts, and re-downloadable
  # Steam binaries (steamapps/common) are excluded, because Vega holds the
  # local maintenance decryption key; treat exclusions as best-effort hygiene
  # rather than a cryptographic boundary. Obsidian vaults live under
  # ~/Documents/SecondBrain.
  candidatePaths = [
    "${homeDir}/Documents"
    "${homeDir}/Projects"
    "${homeDir}/Pictures"
    "${homeDir}/Desktop"
    "${homeDir}/.config/jj/repos"
    "${homeDir}/.local/share/direnv/allow"
    "${homeDir}/.local/share/zoxide"
    "${homeDir}/.local/share/Steam/userdata"
  ];

  # Emit only declared paths that exist on this workstation so missing
  # optional directories (e.g. Steam userdata on a host without Steam games)
  # do not cause restic exit code 3. Fails cleanly if none exist.
  existingPathsScript = ''
    found=0
    for p in ${lib.concatMapStringsSep " " lib.escapeShellArg candidatePaths}; do
      if [ -e "$p" ]; then
        printf '%s\n' "$p"
        found=1
      fi
    done
    if [ "$found" -eq 0 ]; then
      printf 'workstation-backup: none of the declared paths exist\n' >&2
      exit 1
    fi
  '';

  # Probe Vega's Tailscale Restic REST port before starting the backup.
  # Under systemd ExecCondition=, a non-zero exit (1-254) cleanly skips the
  # run when off-tailnet or offline instead of marking the unit failed.
  vegaReachable = pkgs.writeShellApplication {
    name = "workstation-backup-probe-vega";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      endpoint="''${WORKSTATION_BACKUP_PROBE_URL:-http://vega:8000/}"
      exec curl --silent --output /dev/null --connect-timeout 2 --max-time 3 "$endpoint"
    '';
  };

  hostSetupWorkstationBackup = pkgs.writeShellApplication {
    name = "host-setup-workstation-backup";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.restic
      pkgs.systemd
    ];
    runtimeEnv = {
      HOST_NAME = hostName;
    };
    text = builtins.readFile ./host-setup-workstation-backup.sh;
  };

  backupRestoreDrill = pkgs.writeShellApplication {
    name = "backup-restore-drill";
    runtimeInputs = [
      pkgs.python3
      pkgs.restic
    ];
    text = ''
      exec python3 ${./backup-restore-drill.py} "$@"
    '';
  };
in
{
  systemd.tmpfiles.rules = [
    "d ${secretsDir} 0700 root root -"
  ];

  services.restic.backups.workstation-to-vega = {
    inherit repositoryFile passwordFile;
    initialize = true;
    paths = [ ];
    dynamicFilesFrom = existingPathsScript;
    timerConfig = {
      OnCalendar = "*-*-* 12,21:30:00";
      RandomizedDelaySec = "15min";
      Persistent = true;
    };
    extraBackupArgs = [
      "--one-file-system"
      "--exclude-caches"
      "--retry-lock"
      "15m"
      "--tag=${hostName}"
      "--tag=workstation"
    ];
    exclude = [
      "**/__pycache__"
      "**/.venv"
      "**/node_modules"
      "**/target"
      "**/.direnv"
      "**/.cache"
      "**/Cache"
      "**/Cache_*"
      "**/Code Cache"
      "**/GPUCache"
      "**/.ruff_cache"
      "**/.mypy_cache"
      "**/.pytest_cache"
      "**/.astro"
      "**/.wrangler"
      "**/community-templates"
      "**/telegram.token"
      "**/protected-keys"
      "**/secrets"
      "**/*.age"
      "**/*.agekey"
      "**/*.pem"
      "**/*.key"
      "**/.env"
      "**/.env.*"
      "**/.envrc"
      "**/.npmrc"
      "**/*id_ed25519*"
      "**/*id_rsa*"
      "**/auth.json"
      "**/.credentials.json"
      "**/*.sqlite-wal"
      "**/*.sqlite-shm"
    ];
  };

  systemd.services.restic-backups-workstation-to-vega = {
    after = [
      "network-online.target"
      "tailscaled.service"
    ];
    unitConfig = {
      ConditionACPower = true;
      ConditionPathExists = [
        repositoryFile
        passwordFile
      ];
    };
    serviceConfig = {
      Nice = 10;
      IOSchedulingClass = "idle";
      ExecCondition = "${lib.getExe vegaReachable}";
    };
  };

  environment.systemPackages = [
    backupRestoreDrill
    hostSetupWorkstationBackup
  ];
}
