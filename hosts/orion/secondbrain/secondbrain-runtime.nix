{ codexPackage }:
{ lib, pkgs, ... }:

let
  orionContract = import ./contract.nix { inherit lib; };
  inherit (orionContract)
    userName
    homeDirectory
    vaultPath
    secondbrainExecutable
    secondbrainState
    maintenancePrompt
    conversationWorkspace
    codexHome
    codexHomeRelative
    mkSecondbrainMcpServer
    ;
  # Bump this only when the durable maintenance workflow changes.  The
  # revision is part of the daily receipt identity so an accepted rollout can
  # be exercised once on the deployment day without replaying an older
  # generation's final receipt.
  maintenanceContract = "owner-soft-schedule-v3";
  codexConfig = "${codexHome}/config.toml";
  codexHomeAuth = "${codexHome}/auth.json";
  maintenanceCodexProfileName = "secondbrain-maintenance";
  maintenanceCodexProfilePath = "${codexHome}/${maintenanceCodexProfileName}.config.toml";
  obExecutable = "${homeDirectory}/.local/bin/ob";
  authToken = "${homeDirectory}/.config/obsidian-headless/auth_token";

  # Complete profile layer for `codex --strict-config -p secondbrain-maintenance`.
  # Codex 0.175+ deprecated `-c`/`--config` and validates profile TOMLs under
  # `--strict-config` with full `[mcp_servers.*]` transport definitions.
  maintenanceCodexProfile =
    (pkgs.formats.toml { }).generate "secondbrain-maintenance-codex-profile.toml"
      {
        approval_policy = "never";
        mcp_servers.secondbrain = mkSecondbrainMcpServer {
          profile = "foreground";
          required = true;
          enabledTools = [
            "secondbrain_context"
            "secondbrain_conversation_open"
            "secondbrain_conversation_get"
            "secondbrain_conversation_list"
            "secondbrain_conversation_reconcile"
            "secondbrain_schedule_infer_apply"
            "secondbrain_mutation_propose"
            "secondbrain_review_list"
            "secondbrain_review_resolve"
            "secondbrain_structural_audit"
            "secondbrain_semantic_audit_prepare"
          ];
        };
      };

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
      # Codex silently ignores a missing `-p` profile file and falls back to base
      # `config.toml` (which enables `secondbrain_mutation_apply`); fail closed.
      test -f ${lib.escapeShellArg maintenanceCodexProfilePath}

      ${orionContract.checkBlobHelper}
      check_provider() {
        ${orionContract.mkCheckBlobLines orionContract.maintenanceBlobs}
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
      receipt_file="$(mktemp "$runtime_dir/receipt.XXXXXX.json")"
      trap 'rm -f "$output" "$receipt_file"' EXIT

      get_receipt_state() {
        local rc=0
        jq -cn \
          --arg request_id "$1" \
          --arg conversation_id "$conversation_id" \
          '{
            schema: "secondbrain.request.v1",
            request_id: $request_id,
            operation: "conversation.get",
            arguments: { conversation_id: $conversation_id }
          }' \
        | ${lib.escapeShellArg secondbrainExecutable} call \
            --vault-root ${lib.escapeShellArg vaultPath} \
            --state-root ${lib.escapeShellArg secondbrainState} >"$receipt_file" 2>/dev/null || rc=$?

        # The pinned CLI reports a missing conversation only in its error
        # message. Correlate that response just as strictly as a found receipt.
        if ! jq -ser --arg rid "$1" --arg cid "$conversation_id" --argjson rc "$rc" '
          select(length == 1) | .[0] |
          select(type == "object" and .schema == "secondbrain.response.v1"
                 and .operation == "conversation.get" and .request_id == $rid
                 and .exit_code == $rc and has("result") and has("error")) |
          if $rc == 0 and .ok == true and .error == null
             and (.result | type) == "object" and .result.conversation_id == $cid then
            .result.state | select(. == "open" or . == "pending" or . == "no-op"
                                   or . == "reconciled" or . == "needs-review")
          elif $rc == 3 and .ok == false and .result == null
             and .error.code == "CONVERSATION_NOT_FOUND"
             and .error.message == ("conversation receipt does not exist: " + $cid) then
            "missing"
          else empty end
        ' "$receipt_file" 2>/dev/null; then
          printf 'SecondBrain maintenance received an invalid or unexpected receipt state (exit %s).\n' "$rc" >&2
          if [[ "$rc" -ne 0 ]]; then return "$rc"; fi
          return 1
        fi
      }

      # Reuse verified final receipts on same-generation systemd retries.
      existing_state="$(get_receipt_state "maintenance-preflight-$period")"
      case "$existing_state" in
        no-op|reconciled|needs-review)
          jq -cn --arg receipt_state "$existing_state" '{
            status: (if $receipt_state == "needs-review" then "needs-review" else "ok" end),
            receipt_state: $receipt_state,
            summary: "Verified the existing daily maintenance receipt. Skipped the duplicate model turn."
          }'
          exit 0
          ;;
        missing|open|pending) ;;
        *) exit 1 ;;
      esac

      prompt="$(sed \
        -e "s|@@CONVERSATION_ID@@|$conversation_id|g" \
        -e "s|@@AUDIT_ID@@|$audit_id|g" \
        -e "s|@@WORKSPACE@@|${conversationWorkspace}|g" \
        -e "s|@@NOW@@|$now|g" \
        -e "s|@@SINCE@@|$since|g" \
        ${lib.escapeShellArg maintenancePrompt})"

      ${lib.getExe codexPackage} \
        --strict-config \
        -p ${lib.escapeShellArg maintenanceCodexProfileName} \
        exec \
        --ephemeral \
        -C ${lib.escapeShellArg conversationWorkspace} \
        -s read-only \
        --output-schema ${maintenanceOutputSchema} \
        --output-last-message "$output" \
        "$prompt" >/dev/null 2>&1 || {
          rc=$?
          printf 'SecondBrain maintenance model invocation failed (exit %s).\n' "$rc" >&2
          exit "$rc"
        }

      check_provider
      receipt_state="$(get_receipt_state "maintenance-receipt-$period")"
      if ! jq -esc --arg state "$receipt_state" '
        select(length == 1) | .[0] |
        select(type == "object" and .receipt_state == $state
               and (.summary | type == "string" and length > 0)
               and ((.status == "ok" and ($state == "no-op" or $state == "reconciled"))
                    or (.status == "needs-review" and $state == "needs-review"))) |
        {status, receipt_state, summary}
      ' "$output" 2>/dev/null; then
        echo 'SecondBrain maintenance output does not match a verified final receipt.' >&2
        exit 1
      fi
    '';
  };
  hostSetupObsidianSync = pkgs.writeShellApplication {
    name = "host-setup-obsidian-sync";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.nodejs_22
      pkgs.systemd
    ];
    runtimeEnv = {
      HOME_DIR = homeDirectory;
      USER_NAME = userName;
      OB_BIN = obExecutable;
      AUTH_TOKEN = authToken;
      VAULT_PATH = vaultPath;
    };
    text = builtins.readFile ./host-setup-obsidian-sync.sh;
  };
in
{
  home-manager.users.${userName} = {
    home = {
      packages = [ hostSetupObsidianSync ];
      file."${codexHomeRelative}/${maintenanceCodexProfileName}.config.toml".source =
        maintenanceCodexProfile;
    };

    systemd.user = {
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
              codexHomeAuth
              codexConfig
              maintenanceCodexProfilePath
              maintenancePrompt
            ];
            StartLimitIntervalSec = 1800;
            StartLimitBurst = 2;
          };

          Service = orionContract.userServiceHardening // {
            Type = "oneshot";
            ExecStart = lib.getExe maintenanceRunner;
            StandardOutput = "null";
            StandardError = "journal";
            WorkingDirectory = conversationWorkspace;
            Restart = "on-failure";
            RestartSec = 300;
            TimeoutStartSec = "20min";
            KillMode = "control-group";
            UMask = "0077";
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
  };
}
