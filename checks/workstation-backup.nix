{
  lib,
  neumann,
  pkgs,
  torvalds,
  turing,
  vega,
}:
let
  workstations = {
    inherit
      neumann
      torvalds
      turing
      ;
  };
  vegaCfg = vega.config;
  torvaldsCfg = torvalds.config;
  torvaldsBackup = torvaldsCfg.services.restic.backups.workstation-to-vega;
  torvaldsUnit = torvaldsCfg.systemd.services.restic-backups-workstation-to-vega;
  probeExe = torvaldsUnit.serviceConfig.ExecCondition;
  dynamicScript = pkgs.writeShellScript "workstation-dynamic-files-from" torvaldsBackup.dynamicFilesFrom;

  forbiddenFragments = [
    ".ssh"
    ".gnupg"
    "keyrings"
    "1Password"
    ".config/gh"
    "auth.json"
    "orion-t3-recovery.agekey"
    "/etc/age"
    "steamapps"
    "history.txt"
    ".cache"
  ];
  leakedInDynamic = builtins.filter (
    frag: lib.hasInfix frag torvaldsBackup.dynamicFilesFrom
  ) forbiddenFragments;

  requiredExcludes = [
    "**/secrets"
    "**/*.age"
    "**/*.agekey"
    "**/*.pem"
    "**/*.key"
    "**/.env"
    "**/.env.*"
    "**/.envrc"
    "**/.npmrc"
    "**/auth.json"
    "**/.credentials.json"
    "**/node_modules"
    "**/.venv"
    "**/.direnv"
  ];
  missingExcludes = builtins.filter (
    pat: !(builtins.elem pat torvaldsBackup.exclude)
  ) requiredExcludes;

  hostSetupExe =
    let
      pkg = lib.findFirst (
        p: lib.getName p == "host-setup-workstation-backup"
      ) null torvaldsCfg.environment.systemPackages;
    in
    if pkg == null then throw "missing host-setup-workstation-backup on torvalds" else lib.getExe pkg;
in
assert lib.assertMsg
  (lib.all (
    hostName:
    let
      cfg = workstations.${hostName}.config;
      b = cfg.services.restic.backups.workstation-to-vega;
      u = cfg.systemd.services.restic-backups-workstation-to-vega;
      vm = vegaCfg.services.restic.backups."${hostName}-maintenance";
      vu = vegaCfg.systemd.services."restic-backups-${hostName}-maintenance";
    in
    b.repository == null
    && b.repositoryFile == "/var/lib/workstation-backup-secrets/repository"
    && b.passwordFile == "/var/lib/workstation-backup-secrets/repo-password"
    && b.initialize
    && b.paths == [ ]
    && b.dynamicFilesFrom != null
    && builtins.elem "--tag=${hostName}" b.extraBackupArgs
    && u.unitConfig.ConditionACPower
    && builtins.elem "/var/lib/workstation-backup-secrets/repository" u.unitConfig.ConditionPathExists
    && builtins.elem "/var/lib/workstation-backup-secrets/repo-password" u.unitConfig.ConditionPathExists
    && (u.serviceConfig.ExecCondition or "") != ""
    && u.serviceConfig.Nice == 10
    && u.serviceConfig.IOSchedulingClass == "idle"
    && vm.repository == "/srv/restic/${hostName}"
    && vm.passwordFile == "/var/lib/vega-restic-secrets/${hostName}-password"
    && vm.paths == [ ]
    && vm.user == "restic"
    && vm.runCheck
    && builtins.length vm.pruneOpts > 0
    && builtins.elem "/srv" vu.unitConfig.RequiresMountsFor
    && builtins.elem "/srv/restic/${hostName}/config" vu.unitConfig.ConditionPathExists
  ) (builtins.attrNames workstations))
  "All workstations and Vega must wire AC-gated, offline-skipping, append-only workstation backups and maintenance.";
assert lib.assertMsg (
  leakedInDynamic == [ ]
) "Workstation backup must not select credential or cache paths: ${toString leakedInDynamic}";
assert lib.assertMsg (
  missingExcludes == [ ]
) "Workstation backup is missing required excludes: ${toString missingExcludes}";
pkgs.runCommand "workstation-backup-contract" { } ''
  set -euo pipefail
  ${hostSetupExe} --help >/dev/null

  # Exercise the real restic-rest-server (--append-only --private-repos),
  # real restic backup/restore/append-only enforcement, dynamicFilesFrom,
  # exclude filters, and the offline/online ExecCondition probe.
  ${lib.getExe pkgs.python3} - \
    ${lib.escapeShellArg (lib.getExe pkgs.restic)} \
    ${lib.escapeShellArg (lib.getExe' pkgs.restic-rest-server "rest-server")} \
    ${lib.escapeShellArg (lib.getExe' pkgs.apacheHttpd "htpasswd")} \
    ${lib.escapeShellArg probeExe} \
    ${lib.escapeShellArg (builtins.toJSON torvaldsBackup.exclude)} \
    ${lib.escapeShellArg "${dynamicScript}"} <<'PY'
  import json
  import os
  from pathlib import Path
  import socket
  import subprocess
  import sys
  import tempfile
  import time

  restic_bin, rest_server_bin, htpasswd_bin, probe_exe, excludes_json, dynamic_script = sys.argv[1:]
  excludes = json.loads(excludes_json)

  # Find a free localhost port in the Nix sandbox.
  with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
      s.bind(("127.0.0.1", 0))
      port = s.getsockname()[1]

  with tempfile.TemporaryDirectory(prefix="ws-backup-test-") as tmp:
      root = Path(tmp)
      srv_data = root / "srv-restic"
      srv_data.mkdir()
      htpasswd = root / "htpasswd"
      subprocess.run(
          [htpasswd_bin, "-B", "-C", "4", "-c", "-i", str(htpasswd), "torvalds"],
          input="test-http-pass\n",
          text=True,
          check=True,
          capture_output=True,
      )

      # 1. Probe exits non-zero (clean systemd ExecCondition skip) when server is down.
      down_res = subprocess.run(
          [probe_exe],
          env={**os.environ, "WORKSTATION_BACKUP_PROBE_URL": f"http://127.0.0.1:{port}/"},
          capture_output=True,
          text=True,
      )
      assert 1 <= down_res.returncode <= 254, f"expected clean skip rc (1-254), got {down_res.returncode}"

      # 2. Start real restic-rest-server in --append-only --private-repos mode.
      server = subprocess.Popen(
          [
              rest_server_bin,
              "--listen", f"127.0.0.1:{port}",
              "--path", str(srv_data),
              "--append-only",
              "--private-repos",
              "--htpasswd-file", str(htpasswd),
          ],
          stdout=subprocess.PIPE,
          stderr=subprocess.PIPE,
          text=True,
      )
      try:
          # Wait for server to accept connections.
          deadline = time.monotonic() + 10.0
          while time.monotonic() < deadline:
              up_res = subprocess.run(
                  [probe_exe],
                  env={**os.environ, "WORKSTATION_BACKUP_PROBE_URL": f"http://127.0.0.1:{port}/"},
                  capture_output=True,
                  text=True,
              )
              if up_res.returncode == 0:
                  break
              time.sleep(0.1)
          else:
              raise RuntimeError("rest-server failed to start in time")

          # 3. Verify dynamicFilesFrom skips missing optional paths cleanly by
          #    running the generated script against a synthetic fixture home.
          fake_home = root / "home" / "jungblee"
          (fake_home / "Documents" / "SecondBrain").mkdir(parents=True)
          (fake_home / "Documents" / "SecondBrain" / "note.md").write_text("# Obsidian Vault\n", encoding="utf-8")
          (fake_home / "Projects" / "jj-test").mkdir(parents=True)
          (fake_home / "Projects" / "jj-test" / "main.c").write_text("int main(void){return 0;}\n", encoding="utf-8")
          (fake_home / "Projects" / "jj-test" / ".env").write_text("SECRET=never\n", encoding="utf-8")
          (fake_home / "Projects" / "jj-test" / "orion-t3-recovery.agekey").write_text("AGE-SECRET-KEY-NEVER\n", encoding="utf-8")
          (fake_home / "Projects" / "jj-test" / "node_modules").mkdir()
          (fake_home / "Projects" / "jj-test" / "node_modules" / "junk.js").write_text("x\n", encoding="utf-8")
          # Intentionally leave Desktop, Pictures, Steam/userdata absent!

          patched_dyn = root / "dyn.sh"
          patched_dyn.write_text(
              Path(dynamic_script).read_text(encoding="utf-8").replace("/home/jungblee", str(fake_home)),
              encoding="utf-8",
          )
          patched_dyn.chmod(0o700)
          dyn_out = subprocess.run([str(patched_dyn)], check=True, text=True, capture_output=True).stdout.splitlines()
          assert dyn_out == [str(fake_home / "Documents"), str(fake_home / "Projects")], dyn_out

          # 4. Run real restic init + backup against append-only rest-server.
          repo_file = root / "repo"
          repo_file.write_text(f"rest:http://torvalds:test-http-pass@127.0.0.1:{port}/torvalds\n", encoding="utf-8")
          pw_file = root / "pw"
          pw_file.write_text("test-encryption-pass\n", encoding="utf-8")
          files_from = root / "includes"
          files_from.write_text("\n".join(dyn_out) + "\n", encoding="utf-8")
          exclude_file = root / "excludes"
          exclude_file.write_text("\n".join(excludes) + "\n", encoding="utf-8")

          base_env = {**os.environ, "RESTIC_CACHE_DIR": str(root / "cache")}
          common = [restic_bin, "--repository-file", str(repo_file), "--password-file", str(pw_file)]
          subprocess.run([*common, "init"], env=base_env, check=True, capture_output=True, text=True)
          subprocess.run(
              [*common, "backup", "--files-from", str(files_from), "--exclude-file", str(exclude_file)],
              env=base_env,
              check=True,
              capture_output=True,
              text=True,
          )

          # 5. Append-only enforcement: client MUST NOT be able to delete snapshots.
          del_res = subprocess.run(
              [*common, "forget", "--prune", "--keep-last", "0", "--unsafe-allow-remove-all"],
              env=base_env,
              capture_output=True,
              text=True,
          )
          assert del_res.returncode != 0, "append-only rest-server must reject client deletes"

          # 6. Vega-side local check + restore verifies data integrity & excludes.
          local_repo = srv_data / "torvalds"
          local_common = [restic_bin, "--repo", str(local_repo), "--password-file", str(pw_file)]
          snaps = json.loads(
              subprocess.run([*local_common, "snapshots", "--json"], env=base_env, check=True, capture_output=True, text=True).stdout
          )
          assert len(snaps) == 1, snaps
          subprocess.run([*local_common, "check", "--read-data"], env=base_env, check=True, capture_output=True, text=True)
          restore_dir = root / "restore"
          restore_dir.mkdir()
          subprocess.run(
              [*local_common, "restore", "latest", "--target", str(restore_dir)],
              env=base_env,
              check=True,
              capture_output=True,
              text=True,
          )
          restored_home = restore_dir / str(fake_home).lstrip("/")
          assert (restored_home / "Documents" / "SecondBrain" / "note.md").read_text(encoding="utf-8") == "# Obsidian Vault\n"
          assert (restored_home / "Projects" / "jj-test" / "main.c").read_text(encoding="utf-8") == "int main(void){return 0;}\n"
          assert not (restored_home / "Projects" / "jj-test" / ".env").exists()
          assert not (restored_home / "Projects" / "jj-test" / "orion-t3-recovery.agekey").exists()
          assert not (restored_home / "Projects" / "jj-test" / "node_modules").exists()
      finally:
          server.terminate()
          server.wait(timeout=5)
  PY

  # Exercise non-root host-setup-workstation-backup --status against stubbed
  # systemd states (battery skip stays non-fatal, failed service fails).
  stubs="$(mktemp -d)"
  trap 'rm -rf "$stubs"' EXIT
  cat >"$stubs/systemctl" <<'EOF'
  #!${pkgs.runtimeShell}
  if [ "$1" = "is-active" ]; then
    [ "''${@: -1}" = "restic-backups-workstation-to-vega.timer" ] || exit 1
    exit 0
  fi
  if [ "$1" = "show" ]; then
    [ "''${@: -1}" = "restic-backups-workstation-to-vega.service" ] || exit 1
    printf 'ActiveState=%s\n' "''${STUB_ACTIVE_STATE:-inactive}"
    printf 'Result=%s\n' "''${STUB_RESULT:-success}"
    printf 'ConditionResult=%s\n' "''${STUB_CONDITION_RESULT:-yes}"
    printf 'ConditionTimestamp=%s\n' "''${STUB_CONDITION_TS-Sat 2027-01-02 12:30:00 KST}"
    printf 'ExecMainExitTimestamp=%s\n' "''${STUB_EXIT_TS:-Sat 2027-01-02 12:31:00 KST}"
    exit 0
  fi
  exit 1
  EOF
  cat >"$stubs/curl" <<'EOF'
  #!${pkgs.runtimeShell}
  exit 7
  EOF
  chmod 0700 "$stubs/systemctl" "$stubs/curl"

  ws_ok="$(PATH="$stubs:$PATH" ${pkgs.bash}/bin/bash -euo pipefail ${../roles/jungblee-workstation/host-setup-workstation-backup.sh} --status)"
  ${pkgs.gnugrep}/bin/grep -Fq "not seen without root" <<<"$ws_ok"
  ${pkgs.gnugrep}/bin/grep -Fq "result=success, condition=yes" <<<"$ws_ok"

  ws_batt="$(PATH="$stubs:$PATH" STUB_CONDITION_RESULT=no STUB_CONDITION_TS="Sat 2027-01-02 12:30:00 KST" \
    ${pkgs.bash}/bin/bash -euo pipefail ${../roles/jungblee-workstation/host-setup-workstation-backup.sh} --status)"
  ${pkgs.gnugrep}/bin/grep -Fq "skipped (battery or credentials missing)" <<<"$ws_batt"

  if PATH="$stubs:$PATH" STUB_ACTIVE_STATE=inactive STUB_RESULT=exit-code \
    ${pkgs.bash}/bin/bash -euo pipefail ${../roles/jungblee-workstation/host-setup-workstation-backup.sh} --status >/dev/null 2>&1; then
    echo "non-root host-setup-workstation-backup --status succeeded despite failed service" >&2
    exit 1
  fi

  touch "$out"
''
