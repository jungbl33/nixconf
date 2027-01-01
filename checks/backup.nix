{
  lib,
  orion,
  pkgs,
  vega,
}:
let
  vegaCfg = vega.config;
  orionCfg = orion.config;

  resticServer = vegaCfg.services.restic.server;
  vegaMaint = vegaCfg.services.restic.backups.orion-maintenance;
  vegaMaintUnit = vegaCfg.systemd.services.restic-backups-orion-maintenance;
  vegaR2CopyUnit = vegaCfg.systemd.services.restic-copy-orion-to-r2;
  vegaR2CopyTimer = vegaCfg.systemd.timers.restic-copy-orion-to-r2;
  vegaServerUnit = vegaCfg.systemd.services.restic-rest-server;
  vegaTailscalePorts =
    vegaCfg.networking.firewall.interfaces.${vegaCfg.services.tailscale.interfaceName}.allowedTCPPorts;
  vegaPublicPorts = vegaCfg.networking.firewall.allowedTCPPorts;

  orionBackup = orionCfg.services.restic.backups.orion-to-vega;
  orionBackupUnit = orionCfg.systemd.services.restic-backups-orion-to-vega;

  sqlite = lib.getExe pkgs.sqlite;
  prepareScript = pkgs.writeScript "backupPrepareCommand" orionBackup.backupPrepareCommand;
  preStart = builtins.head orionBackupUnit.serviceConfig.ExecStartPre;

  forbiddenPathFragments = [
    "userdata/secrets"
    "userdata/providers"
    "userdata/logs"
    "telegram.token"
    "protected-keys"
    ".ssh"
    ".codex/auth.json"
    "atticd-secrets"
    "orion-backup-secrets"
  ];
  leakedBackupPaths = builtins.filter (
    path: lib.any (frag: lib.hasInfix frag path) forbiddenPathFragments
  ) orionBackup.paths;

  requiredPaths = [
    "/home/jungblee/Documents"
    "/home/jungblee/Projects"
    "/home/jungblee/.codex/history.jsonl"
    "/home/jungblee/.local/share/t3code/workspaces/conversation"
    "/home/jungblee/.claude/projects/-home-jungblee--local-state-t3code-orion-projects-bot-bus/memory"
    "/home/jungblee/.config/systemd/user"
  ];
  missingPaths = builtins.filter (path: !(builtins.elem path orionBackup.paths)) requiredPaths;

  requiredExcludes = [
    "**/telegram.token"
    "**/protected-keys"
    "**/secrets"
    "**/*.age"
    "**/.venv"
    "**/node_modules"
    "**/.ruff_cache"
    "/home/jungblee/Projects/cplings/build"
  ];
  missingExcludes = builtins.filter (pat: !(builtins.elem pat orionBackup.exclude)) requiredExcludes;

  findPkg =
    hostCfg: name:
    let
      pkg = lib.findFirst (p: lib.getName p == name) null hostCfg.environment.systemPackages;
    in
    if pkg == null then throw "missing ${name} in environment.systemPackages" else lib.getExe pkg;

  hostSetupResticServerExe = findPkg vegaCfg "host-setup-restic-server";
  hostSetupBackupExe = findPkg orionCfg "host-setup-backup";
in
# Vega restic REST server: Tailscale-only, append-only, private repos, /srv gated.
assert resticServer.enable;
assert resticServer.dataDir == "/srv/restic";
assert resticServer.appendOnly;
assert resticServer.privateRepos;
assert resticServer.htpasswd-file == "/var/lib/vega-restic-secrets/htpasswd";
assert builtins.elem 8000 vegaTailscalePorts;
assert !(builtins.elem 8000 vegaPublicPorts);
assert builtins.elem "/srv" vegaServerUnit.unitConfig.RequiresMountsFor;
assert vegaServerUnit.unitConfig.ConditionPathExists == "/var/lib/vega-restic-secrets/htpasswd";

# Vega local prune/check runs as `restic` (matching rest-server ownership) with no upload paths.
assert vegaMaint.repository == "/srv/restic/orion";
assert vegaMaint.passwordFile == "/var/lib/vega-restic-secrets/orion-password";
assert vegaMaint.paths == [ ];
assert vegaMaint.user == "restic";
assert vegaMaint.runCheck;
assert builtins.length vegaMaint.pruneOpts > 0;
assert builtins.elem "/srv" vegaMaintUnit.unitConfig.RequiresMountsFor;

# Vega weekly R2 off-site copy runs as `restic`, gated on R2 credentials and /srv mount.
assert vegaR2CopyUnit.serviceConfig.User == "restic";
assert vegaR2CopyUnit.serviceConfig.Group == "restic";
assert vegaR2CopyUnit.serviceConfig.EnvironmentFile == "/var/lib/vega-restic-secrets/r2-env";
assert vegaR2CopyUnit.serviceConfig.CacheDirectory == "restic-copy-orion-to-r2";
assert builtins.elem "/srv" vegaR2CopyUnit.unitConfig.RequiresMountsFor;
assert builtins.elem "/var/lib/vega-restic-secrets/r2-repository"
  vegaR2CopyUnit.unitConfig.ConditionPathExists;
assert builtins.elem "/var/lib/vega-restic-secrets/r2-password"
  vegaR2CopyUnit.unitConfig.ConditionPathExists;
assert builtins.elem "/var/lib/vega-restic-secrets/r2-env"
  vegaR2CopyUnit.unitConfig.ConditionPathExists;
assert vegaR2CopyTimer.timerConfig.OnCalendar == "Sun *-*-* 06:30:00";
assert vegaR2CopyTimer.timerConfig.Persistent;

# Orion client: credentials kept out of Nix store, sensitive/cache trees excluded.
assert orionBackup.repository == null;
assert orionBackup.repositoryFile == "/var/lib/orion-backup-secrets/repository";
assert orionBackup.passwordFile == "/var/lib/orion-backup-secrets/repo-password";
assert orionBackup.initialize;
assert leakedBackupPaths == [ ];
assert !(builtins.elem "/home/jungblee/.codex" orionBackup.paths);
assert missingPaths == [ ];
assert missingExcludes == [ ];
assert orionBackupUnit.serviceConfig.PrivateTmp;
assert builtins.elem "/var/lib/orion-backup-secrets/repository"
  orionBackupUnit.unitConfig.ConditionPathExists;
assert builtins.elem "/var/lib/orion-backup-secrets/repo-password"
  orionBackupUnit.unitConfig.ConditionPathExists;

pkgs.runCommand "backup-contract" { } ''
  ${hostSetupResticServerExe} --help >/dev/null
  ${hostSetupBackupExe} --help >/dev/null

  # Run the same hook that the generated systemd pre-start script invokes.
  grep -Fxq "${prepareScript}" "${preStart}"

  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  staged="$work/Orion's staging"
  restore="$work/restore"
  export ORION_BACKUP_STAGING_DIR="$staged"
  export ORION_BACKUP_T3_DB="$work/statev2.sqlite"
  export ORION_BACKUP_AVEN_DB="$work/aven/db.sqlite"
  export ORION_BACKUP_AVEN_SYNC_DB="$work/aven/server/sync-server.sqlite"
  export ORION_BACKUP_BOT_DB="$work/bot-bus/bot.sqlite"
  export ORION_BACKUP_BUS_DB="$work/bot-bus/bus.sqlite"

  mkdir -p "$work/aven" "$restore"
  ${sqlite} "$ORION_BACKUP_AVEN_DB" <<'SQL'
  PRAGMA journal_mode=WAL;
  CREATE TABLE items AS SELECT 'aven' AS name;
  SQL
  test ! -e "$ORION_BACKUP_AVEN_DB-wal"
  test ! -e "$ORION_BACKUP_AVEN_DB-shm"

  # Keep the writer open so the committed rows are still in the WAL, and
  # leave a third row uncommitted while the hook takes its snapshot.
  ${lib.getExe pkgs.python3} - <<'PY'
  import os
  import sqlite3
  import subprocess

  db = sqlite3.connect(os.environ["ORION_BACKUP_T3_DB"])
  assert db.execute("PRAGMA journal_mode=WAL").fetchone() == ("wal",)
  db.execute("CREATE TABLE messages (id INTEGER PRIMARY KEY, body TEXT NOT NULL)")
  db.execute("INSERT INTO messages (body) VALUES ('hello-orion-backup'), ('wal-committed-row')")
  db.commit()
  db.execute("INSERT INTO messages (body) VALUES ('uncommitted')")

  # The single-UID Nix sandbox covers only the non-root branch (id -u != 0).
  # Orion has no /dev/kvm for a NixOS VM test. Verify the root setpriv, work
  # directory, chown and chmod path live on Orion with the first
  # sudo systemctl start restic-backups-orion-to-vega.service
  # followed by sudo host-setup-backup --status.
  subprocess.run(["${prepareScript}"], check=True)
  db.close()
  PY

  test "$(stat -c %a "$staged")" = 700
  test "$(ls -A "$staged")" = $'aven-db.sqlite\nt3-statev2.sqlite'
  # Snapshotting a cleanly closed WAL database must not leak -wal/-shm sidecars.
  test ! -e "$ORION_BACKUP_AVEN_DB-wal"
  test ! -e "$ORION_BACKUP_AVEN_DB-shm"

  check_snapshots() {
    local t3="$1/t3-statev2.sqlite" aven="$1/aven-db.sqlite"
    test -f "$t3"
    test -f "$aven"
    test "$(${sqlite} "$t3" 'PRAGMA integrity_check;')" = ok
    test "$(${sqlite} "$t3" 'SELECT COUNT(*) FROM messages;')" = 2
    test "$(${sqlite} "$t3" 'SELECT body FROM messages ORDER BY id;')" = $'hello-orion-backup\nwal-committed-row'
    test "$(${sqlite} "$aven" 'PRAGMA integrity_check;')" = ok
    test "$(${sqlite} "$aven" 'SELECT COUNT(*) FROM items;')" = 1
    test "$(${sqlite} "$aven" 'SELECT name FROM items;')" = aven
  }
  check_snapshots "$staged"

  export RESTIC_REPOSITORY="$work/repo"
  export RESTIC_PASSWORD_FILE="$work/pw"
  export RESTIC_CACHE_DIR="$work/cache"
  printf 'test-backup-passphrase\n' >"$RESTIC_PASSWORD_FILE"

  ${lib.getExe pkgs.restic} init >/dev/null
  ${lib.getExe pkgs.restic} backup "$staged" >/dev/null
  ${lib.getExe pkgs.restic} check --read-data >/dev/null
  ${lib.getExe pkgs.restic} restore latest --target "$restore" >/dev/null
  check_snapshots "$restore$staged"

  # Exercise Vega-to-R2 non-destructive `restic copy latest`: initialize a second
  # repository with copied chunker parameters, copy twice (idempotency), destroy
  # the primary repo, and verify independent recovery from the off-site copy.
  restore_r2="$work/restore-r2"
  mkdir -p "$restore_r2"
  ${lib.getExe pkgs.restic} init --copy-chunker-params \
    --from-repo "$work/repo" --from-password-file "$RESTIC_PASSWORD_FILE" \
    --repo "$work/r2-repo" --password-file "$RESTIC_PASSWORD_FILE" >/dev/null
  ${lib.getExe pkgs.restic} copy \
    --from-repo "$work/repo" --from-password-file "$RESTIC_PASSWORD_FILE" \
    --repo "$work/r2-repo" --password-file "$RESTIC_PASSWORD_FILE" latest >/dev/null
  ${lib.getExe pkgs.restic} copy \
    --from-repo "$work/repo" --from-password-file "$RESTIC_PASSWORD_FILE" \
    --repo "$work/r2-repo" --password-file "$RESTIC_PASSWORD_FILE" latest >/dev/null
  test "$(${lib.getExe pkgs.restic} --repo "$work/r2-repo" --password-file "$RESTIC_PASSWORD_FILE" snapshots --json | ${lib.getExe pkgs.python3} -c 'import json,sys; print(len(json.load(sys.stdin)))')" = 1
  rm -rf "$work/repo"
  ${lib.getExe pkgs.restic} --repo "$work/r2-repo" --password-file "$RESTIC_PASSWORD_FILE" check --read-data >/dev/null
  ${lib.getExe pkgs.restic} --repo "$work/r2-repo" --password-file "$RESTIC_PASSWORD_FILE" restore latest --target "$restore_r2" >/dev/null
  check_snapshots "$restore_r2$staged"

  if ORION_BACKUP_STAGING_DIR="$work/missing" ORION_BACKUP_T3_DB="$work/missing.sqlite" \
    ${prepareScript} 2>"$work/error"; then
    echo "backup succeeded without the required database" >&2
    exit 1
  fi
  grep -Fq "required SQLite DB missing: $work/missing.sqlite" "$work/error"

  headroom=999999999999
  db_kib="$(du -ck "$ORION_BACKUP_T3_DB" "$ORION_BACKUP_AVEN_DB" | awk 'END {print $1}')"
  if ORION_BACKUP_STAGING_DIR="$work/full" ORION_BACKUP_MIN_FREE_KIB="$headroom" \
    ${prepareScript} 2>"$work/error"; then
    echo "backup succeeded despite insufficient space" >&2
    exit 1
  fi
  grep -Fq "insufficient free space on $work/full" "$work/error"
  grep -Fq "needed=$((headroom + db_kib)) KiB" "$work/error"
  test -d "$work/full"
  test -z "$(ls -A "$work/full")"

  # Exercise non-root host-setup-backup --status against stubbed systemd states:
  # healthy and post-reboot unevaluated runs report credentials as unseen without
  # root, while a failed last result or evaluated ConditionResult=no must fail.
  stubs="$work/stubs"
  mkdir -p "$stubs"
  cat >"$stubs/systemctl" <<'EOF'
  #!${pkgs.runtimeShell}
  if [ "$1" = "is-active" ]; then
    [ "''${@: -1}" = "restic-backups-orion-to-vega.timer" ] || exit 1
    exit "''${STUB_TIMER_RC:-0}"
  fi
  if [ "$1" = "show" ]; then
    [ "''${@: -1}" = "restic-backups-orion-to-vega.service" ] || exit 1
    printf 'ActiveState=%s\n' "''${STUB_ACTIVE_STATE:-inactive}"
    printf 'Result=%s\n' "''${STUB_RESULT:-success}"
    printf 'ConditionResult=%s\n' "''${STUB_CONDITION_RESULT:-yes}"
    printf 'ConditionTimestamp=%s\n' "''${STUB_CONDITION_TS-Sat 2027-01-02 03:30:00 KST}"
    printf 'ExecMainExitTimestamp=%s\n' "''${STUB_EXIT_TS:-Sat 2027-01-02 03:31:45 KST}"
    exit 0
  fi
  exit 1
  EOF
  chmod 0700 "$stubs/systemctl"

  status_ok="$(PATH="$stubs:$PATH" ${pkgs.bash}/bin/bash -euo pipefail ${../hosts/orion/host-setup-backup.sh} --status)"
  grep -Fq "not seen without root" <<<"$status_ok"
  grep -Fq "result=success, condition=yes" <<<"$status_ok"

  # Freshly booted unit whose ConditionPathExists has never been evaluated yet
  # reports ConditionResult=no with an empty ConditionTimestamp; must not fail.
  status_uneval="$(PATH="$stubs:$PATH" STUB_CONDITION_RESULT=no STUB_CONDITION_TS="" \
    ${pkgs.bash}/bin/bash -euo pipefail ${../hosts/orion/host-setup-backup.sh} --status)"
  grep -Fq "condition=not-evaluated" <<<"$status_uneval"
  grep -Fq "not seen without root" <<<"$status_uneval"

  if PATH="$stubs:$PATH" STUB_ACTIVE_STATE=inactive STUB_RESULT=exit-code \
    ${pkgs.bash}/bin/bash -euo pipefail ${../hosts/orion/host-setup-backup.sh} --status >/dev/null 2>&1; then
    echo "non-root host-setup-backup --status succeeded despite inactive service with failed result" >&2
    exit 1
  fi

  if PATH="$stubs:$PATH" STUB_CONDITION_RESULT=no STUB_CONDITION_TS="Sat 2027-01-02 03:30:00 KST" \
    ${pkgs.bash}/bin/bash -euo pipefail ${../hosts/orion/host-setup-backup.sh} --status >/dev/null 2>&1; then
    echo "non-root host-setup-backup --status succeeded despite evaluated ConditionResult=no" >&2
    exit 1
  fi

  touch "$out"
''
