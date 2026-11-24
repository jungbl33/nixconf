{
  lib,
  orion,
  pkgs,
}:
let
  orionHome = orion.config.home-manager.users.jungblee;
  obsidianSyncVaultPath = "/home/jungblee/Projects/SecondBrain";
  obsidianSyncExecutable = "/home/jungblee/.local/bin/ob";
  obsidianSyncAuthToken = "/home/jungblee/.config/obsidian-headless/auth_token";
  obsidianSyncNodeExecutable = lib.getExe orion.pkgs.nodejs_22;
  obsidianSyncUnit = orionHome.xdg.configFile."systemd/user/obsidian-sync.service".source;
  secondbrainMaintenanceUnit =
    orionHome.xdg.configFile."systemd/user/secondbrain-maintenance.service".source;
  secondbrainMaintenanceTimer =
    orionHome.xdg.configFile."systemd/user/secondbrain-maintenance.timer".source;
in
{
  obsidian-sync-unit-contract = pkgs.runCommand "obsidian-sync-unit-contract" { } ''
    ${
      if orion.config.users.users.jungblee.linger then
        ""
      else
        throw "The Orion Obsidian Sync lifecycle requires Jungblee's lingering user manager."
    }

    unit=${lib.escapeShellArg (toString obsidianSyncUnit)}
    for expected in \
      ${lib.escapeShellArg "WantedBy=default.target"} \
      ${lib.escapeShellArg "ConditionFileIsExecutable=${obsidianSyncExecutable}"} \
      ${lib.escapeShellArg "ConditionPathIsDirectory=${obsidianSyncVaultPath}"} \
      ${lib.escapeShellArg "ConditionPathExists=${obsidianSyncAuthToken}"} \
      ${lib.escapeShellArg "ExecStart=${obsidianSyncNodeExecutable} ${obsidianSyncExecutable} sync --path ${obsidianSyncVaultPath} --continuous"} \
      ${lib.escapeShellArg "WorkingDirectory=${obsidianSyncVaultPath}"} \
      ${lib.escapeShellArg "Restart=always"} \
      ${lib.escapeShellArg "RestartSec=15"} \
      ${lib.escapeShellArg "StartLimitIntervalSec=300"} \
      ${lib.escapeShellArg "StartLimitBurst=5"}; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$unit"; then
        echo "generated Obsidian Sync unit is missing: $expected" >&2
        exit 1
      fi
    done

    for forbidden in \
      ${lib.escapeShellArg "ConditionPathIsExecutable="} \
      ${lib.escapeShellArg "/root"} \
      ${lib.escapeShellArg "npx"} \
      ${lib.escapeShellArg "@latest"} \
      ${lib.escapeShellArg "--token"} \
      ${lib.escapeShellArg "self-update"} \
      ${lib.escapeShellArg "ListenStream="} \
      ${lib.escapeShellArg "--host"}; do
      if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$unit"; then
        echo "generated Obsidian Sync unit contains forbidden text: $forbidden" >&2
        exit 1
      fi
    done

    touch "$out"
  '';

  secondbrain-maintenance-unit-contract =
    pkgs.runCommand "secondbrain-maintenance-unit-contract" { }
      ''
        service=${lib.escapeShellArg (toString secondbrainMaintenanceUnit)}
        timer=${lib.escapeShellArg (toString secondbrainMaintenanceTimer)}

        for expected in \
          ${lib.escapeShellArg "ConditionFileIsExecutable=/home/jungblee/Projects/SecondBrain/secondbrain"} \
          ${lib.escapeShellArg "ConditionPathIsDirectory=/home/jungblee/Projects/SecondBrain"} \
          ${lib.escapeShellArg "ConditionPathIsDirectory=/home/jungblee/.local/share/t3code/workspaces/conversation"} \
          ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.local/state/codex/t3-orion/auth.json"} \
          ${lib.escapeShellArg "ConditionPathExists=/home/jungblee/.local/state/codex/t3-orion/config.toml"} \
          ${lib.escapeShellArg "WorkingDirectory=/home/jungblee/.local/share/t3code/workspaces/conversation"} \
          ${lib.escapeShellArg "Type=oneshot"} \
          ${lib.escapeShellArg "Restart=on-failure"} \
          ${lib.escapeShellArg "RestartSec=300"} \
          ${lib.escapeShellArg "TimeoutStartSec=20min"} \
          ${lib.escapeShellArg "KillMode=control-group"} \
          ${lib.escapeShellArg "UMask=0077"}; do
          if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$service"; then
            echo "generated SecondBrain maintenance service is missing: $expected" >&2
            exit 1
          fi
        done

        for expected in \
          ${lib.escapeShellArg "WantedBy=timers.target"} \
          ${lib.escapeShellArg "OnCalendar=*-*-* 04:15:00"} \
          ${lib.escapeShellArg "Persistent=true"} \
          ${lib.escapeShellArg "RandomizedDelaySec=15m"} \
          ${lib.escapeShellArg "Unit=secondbrain-maintenance.service"}; do
          if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" "$timer"; then
            echo "generated SecondBrain maintenance timer is missing: $expected" >&2
            exit 1
          fi
        done

        runner="$(${pkgs.gnused}/bin/sed -n 's/^ExecStart=//p' "$service")"
        if ! test -x "$runner"; then
          echo "maintenance service does not reference one executable runner" >&2
          exit 1
        fi
        for expected in \
          ${lib.escapeShellArg "export CODEX_HOME=/home/jungblee/.local/state/codex/t3-orion"} \
          ${lib.escapeShellArg "calendar_day=\"$(date +%F)\""} \
          ${lib.escapeShellArg "period=\"$calendar_day-owner-soft-schedule-v3\""} \
          ${lib.escapeShellArg "orion-secondbrain-maintenance:$period"} \
          ${lib.escapeShellArg "$calendar_day 00:00:00 2 days ago"} \
          ${lib.escapeShellArg "maintenance-preflight-$period"} \
          ${lib.escapeShellArg "Verified an existing same-generation daily maintenance receipt"} \
          ${lib.escapeShellArg "mcp_servers.secondbrain.required=true"} \
          ${lib.escapeShellArg "mcp_servers.secondbrain.enabled_tools=[\"secondbrain_context\",\"secondbrain_conversation_open\",\"secondbrain_conversation_get\",\"secondbrain_conversation_list\",\"secondbrain_conversation_reconcile\",\"secondbrain_schedule_infer_apply\",\"secondbrain_mutation_propose\",\"secondbrain_review_list\",\"secondbrain_review_resolve\",\"secondbrain_structural_audit\",\"secondbrain_semantic_audit_prepare\"]"} \
          ${lib.escapeShellArg "approval_policy=\"never\""} \
          ${lib.escapeShellArg "--ephemeral"} \
          ${lib.escapeShellArg "-s read-only"} \
          ${lib.escapeShellArg "/home/jungblee/Projects/SecondBrain/Extras/SecondBrain/maintenance-prompt.md"} \
          ${lib.escapeShellArg "check_blob Extras/SecondBrain/maintenance-prompt.md 75c621c0d748703302733f1f8a318ec3e37276da"} \
          ${lib.escapeShellArg "operation: \"conversation.get\""} \
          ${lib.escapeShellArg "/home/jungblee/.local/state/secondbrain/orion-v1"} \
          ${lib.escapeShellArg "no-op:ok|reconciled:ok|needs-review:needs-review"}; do
          if ! ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" "$runner"; then
            echo "SecondBrain maintenance runner is missing: $expected" >&2
            exit 1
          fi
        done

        for forbidden in \
          ${lib.escapeShellArg "rolling_planner.py --apply"} \
          ${lib.escapeShellArg "secondbrain_mutation_apply"} \
          ${lib.escapeShellArg "-s workspace-write"} \
          ${lib.escapeShellArg "danger-full-access"} \
          ${lib.escapeShellArg "T3CODE_HOME"} \
          ${lib.escapeShellArg "127.0.0.1:39773"}; do
          if ${pkgs.gnugrep}/bin/grep -Fq -- "$forbidden" "$runner"; then
            echo "SecondBrain maintenance runner contains forbidden text: $forbidden" >&2
            exit 1
          fi
        done

        touch "$out"
      '';

}
