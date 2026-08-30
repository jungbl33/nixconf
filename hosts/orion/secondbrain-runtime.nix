{ codexPackage }:
{ lib, pkgs, ... }:

let
  userName = "jungblee";
  homeDirectory = "/home/${userName}";
  vaultPath = "${homeDirectory}/Projects/SecondBrain";
  secondbrainExecutable = "${vaultPath}/secondbrain";
  secondbrainState = "${homeDirectory}/.local/state/secondbrain/orion-v1";
  maintenancePrompt = "${vaultPath}/Extras/SecondBrain/maintenance-prompt.md";
  # Bump this only when the durable maintenance workflow changes.  The
  # revision is part of the daily receipt identity so an accepted rollout can
  # be exercised once on the deployment day without replaying an older
  # generation's final receipt.
  maintenanceContract = "owner-soft-schedule-v3";
  conversationWorkspace = "${homeDirectory}/.local/share/t3code/workspaces/conversation";
  codexHome = "${homeDirectory}/.local/state/codex/t3-orion";
  codexConfig = "${codexHome}/config.toml";
  codexAuth = "${codexHome}/auth.json";
  obExecutable = "${homeDirectory}/.local/bin/ob";
  authToken = "${homeDirectory}/.config/obsidian-headless/auth_token";

  maintenanceOutputSchema = pkgs.writeText "secondbrain-maintenance-output.schema.json" (
    builtins.toJSON {
      type = "object";
      properties = {
        status = {
          type = "string";
          enum = [
            "ok"
            "needs-review"
            "failed"
          ];
        };
        receipt_state = {
          type = "string";
          enum = [
            "no-op"
            "reconciled"
            "needs-review"
            "pending"
            "missing"
          ];
        };
        summary = {
          type = "string";
          minLength = 1;
        };
      };
      required = [
        "status"
        "receipt_state"
        "summary"
      ];
      additionalProperties = false;
    }
  );

  maintenanceRunner = pkgs.writeShellApplication {
    name = "secondbrain-maintenance";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
      pkgs.git
      pkgs.jq
      pkgs.util-linux
    ];
    text = ''
      export HOME=${lib.escapeShellArg homeDirectory}
      export CODEX_HOME=${lib.escapeShellArg codexHome}
      export PYTHONUTF8=1
      export TZ=Asia/Seoul

      test -f ${lib.escapeShellArg maintenancePrompt}
      test ! -L ${lib.escapeShellArg maintenancePrompt}

      check_blob() {
        relative_path="$1"
        expected="$2"
        absolute_path=${lib.escapeShellArg vaultPath}/"$relative_path"
        test -f "$absolute_path"
        test ! -L "$absolute_path"
        test "$(git hash-object "$absolute_path")" = "$expected"
      }
      check_provider() {
        check_blob secondbrain 2989d2d47084e5c61b455bae193540be0a7b1810
        check_blob Extras/SecondBrain/__init__.py 9a8ca1c62ae1e61faab49ed9c00ef061277c91f9
        check_blob Extras/SecondBrain/activity.py 1ac81ed843de961121083ad30479fd2f1070775c
        check_blob Extras/SecondBrain/cli.py 64b6afd1c23065297017a4cb43c24f5c8cc2ec68
        check_blob Extras/SecondBrain/core.py 5136a54c103e447b02ab05a4d9c23fe141c14681
        check_blob Extras/SecondBrain/mcp.py 0ae8bd572b3e572a69fef90099d8e604655becd6
        check_blob Extras/SecondBrain/memory.py af16a4f3ce8a7c91bec49a37b5af7c1568192466
        check_blob Extras/TaskNotes/evidence.py 994207ddf7308a2f8222dad5bad36af71fc32136
        check_blob .agents/skills/secondbrain-vault-lint/scripts/audit_vault.py 1549549cae292dd239a899227d834247ed5e7e4f
        check_blob Extras/SecondBrain/maintenance-prompt.md 75c621c0d748703302733f1f8a318ec3e37276da
      }
      check_provider

      calendar_day="$(date +%F)"
      period="$calendar_day-${maintenanceContract}"
      conversation_id="$(uuidgen --sha1 --namespace @dns --name "orion-secondbrain-maintenance:$period")"
      audit_id="orion-daily-$period"
      now="$(date --iso-8601=seconds)"
      since="$(date --date="$calendar_day 00:00:00 2 days ago" --iso-8601=seconds)"
      runtime_dir="''${XDG_RUNTIME_DIR:?}/secondbrain-maintenance"
      install -d -m 0700 "$runtime_dir"
      output="$(mktemp "$runtime_dir/result.XXXXXX.json")"
      trap 'rm -f "$output"' EXIT

      # A same-generation systemd retry must not spend another model turn just
      # to rediscover an already verified final/reviewable daily receipt.  A
      # missing, open, or pending receipt still enters the normal recovery
      # workflow below.
      existing_receipt=""
      if existing_receipt="$(
        jq -cn \
          --arg request_id "maintenance-preflight-$period" \
          --arg conversation_id "$conversation_id" \
          '{
            schema: "secondbrain.request.v1",
            request_id: $request_id,
            operation: "conversation.get",
            arguments: { conversation_id: $conversation_id }
          }' \
        | ${lib.escapeShellArg secondbrainExecutable} call \
            --vault-root ${lib.escapeShellArg vaultPath} \
            --state-root ${lib.escapeShellArg secondbrainState}
      )"; then
        existing_state="$(printf '%s\n' "$existing_receipt" | jq -er '.result.state')"
        case "$existing_state" in
          no-op|reconciled)
            jq -cn \
              --arg receipt_state "$existing_state" \
              '{
                status: "ok",
                receipt_state: $receipt_state,
                summary: "Verified an existing same-generation daily maintenance receipt; no duplicate model turn was started."
              }'
            exit 0
            ;;
          needs-review)
            jq -cn \
              '{
                status: "needs-review",
                receipt_state: "needs-review",
                summary: "Verified an existing same-generation daily maintenance receipt with outstanding review; no duplicate model turn was started."
              }'
            exit 0
            ;;
        esac
      fi

      prompt="$(sed \
        -e "s|@@CONVERSATION_ID@@|$conversation_id|g" \
        -e "s|@@AUDIT_ID@@|$audit_id|g" \
        -e "s|@@WORKSPACE@@|${conversationWorkspace}|g" \
        -e "s|@@NOW@@|$now|g" \
        -e "s|@@SINCE@@|$since|g" \
        ${lib.escapeShellArg maintenancePrompt})"

      ${lib.getExe codexPackage} \
        --strict-config \
        -c 'approval_policy="never"' \
        -c 'mcp_servers.secondbrain.required=true' \
        -c 'mcp_servers.secondbrain.enabled_tools=["secondbrain_context","secondbrain_conversation_open","secondbrain_conversation_get","secondbrain_conversation_list","secondbrain_conversation_reconcile","secondbrain_schedule_infer_apply","secondbrain_mutation_propose","secondbrain_review_list","secondbrain_review_resolve","secondbrain_structural_audit","secondbrain_semantic_audit_prepare"]' \
        exec \
        --ephemeral \
        -C ${lib.escapeShellArg conversationWorkspace} \
        -s read-only \
        --output-schema ${maintenanceOutputSchema} \
        --output-last-message "$output" \
        "$prompt"

      jq -e \
        '(.status == "ok" or .status == "needs-review") and (.summary | length > 0)' \
        "$output" >/dev/null
      check_provider

      receipt="$(
        jq -cn \
          --arg request_id "maintenance-receipt-$period" \
          --arg conversation_id "$conversation_id" \
          '{
            schema: "secondbrain.request.v1",
            request_id: $request_id,
            operation: "conversation.get",
            arguments: { conversation_id: $conversation_id }
          }' \
        | ${lib.escapeShellArg secondbrainExecutable} call \
            --vault-root ${lib.escapeShellArg vaultPath} \
            --state-root ${lib.escapeShellArg secondbrainState}
      )"
      receipt_state="$(printf '%s\n' "$receipt" | jq -er '.result.state')"
      reported_state="$(jq -r '.receipt_state' "$output")"
      reported_status="$(jq -r '.status' "$output")"

      test "$reported_state" = "$receipt_state"
      case "$receipt_state:$reported_status" in
        no-op:ok|reconciled:ok|needs-review:needs-review) ;;
        *)
          echo "SecondBrain maintenance receipt is not a verified completion: $receipt_state/$reported_status" >&2
          exit 1
          ;;
      esac
      jq -c . "$output"
    '';
  };
in
{
  home-manager.users.${userName}.systemd.user = {
    services = {
      obsidian-sync = {
        Unit = {
          Description = "Continuously synchronize the SecondBrain Obsidian vault";
          ConditionFileIsExecutable = obExecutable;
          ConditionPathIsDirectory = vaultPath;
          ConditionPathExists = authToken;
          StartLimitIntervalSec = 300;
          StartLimitBurst = 5;
        };

        Service = {
          Type = "simple";
          ExecStart = "${lib.getExe pkgs.nodejs_22} ${lib.escapeShellArg obExecutable} sync --path ${lib.escapeShellArg vaultPath} --continuous";
          WorkingDirectory = vaultPath;
          Restart = "always";
          RestartSec = 15;
          TimeoutStopSec = 30;
        };

        Install.WantedBy = [ "default.target" ];
      };

      secondbrain-maintenance = {
        Unit = {
          Description = "Evaluate bounded TaskNotes and SecondBrain maintenance";
          ConditionFileIsExecutable = secondbrainExecutable;
          ConditionPathIsDirectory = [
            vaultPath
            conversationWorkspace
          ];
          ConditionPathExists = [
            codexAuth
            codexConfig
            maintenancePrompt
          ];
          StartLimitIntervalSec = 1800;
          StartLimitBurst = 2;
        };

        Service = {
          Type = "oneshot";
          ExecStart = lib.getExe maintenanceRunner;
          WorkingDirectory = conversationWorkspace;
          Restart = "on-failure";
          RestartSec = 300;
          TimeoutStartSec = "20min";
          KillMode = "control-group";
          UMask = "0077";

          LockPersonality = true;
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectControlGroups = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          RestrictSUIDSGID = true;
        };
      };
    };

    timers.secondbrain-maintenance = {
      Unit.Description = "Run daily bounded SecondBrain maintenance";
      Timer = {
        OnCalendar = "*-*-* 04:15:00";
        Persistent = true;
        RandomizedDelaySec = "15m";
        Unit = "secondbrain-maintenance.service";
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
