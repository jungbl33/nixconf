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
    ;
  # Bump this only when the durable maintenance workflow changes.  The
  # revision is part of the daily receipt identity so an accepted rollout can
  # be exercised once on the deployment day without replaying an older
  # generation's final receipt.
  maintenanceContract = "owner-soft-schedule-v3";
  codexConfig = "${codexHome}/config.toml";
  codexHomeAuth = "${codexHome}/auth.json";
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
      trap 'rm -f "$output"' EXIT

      get_conversation_receipt() {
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
            --state-root ${lib.escapeShellArg secondbrainState}
      }

      # A same-generation systemd retry must not spend another model turn just
      # to rediscover an already verified final/reviewable daily receipt.  A
      # missing, open, or pending receipt still enters the normal recovery
      # workflow below.
      existing_receipt=""
      if existing_receipt="$(get_conversation_receipt "maintenance-preflight-$period")"; then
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

      receipt="$(get_conversation_receipt "maintenance-receipt-$period")"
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
  hostSetupObsidianSync = pkgs.writeShellApplication {
    name = "host-setup-obsidian-sync";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.nodejs_22
      pkgs.systemd
    ];
    text = ''
            # host-setup: Install Obsidian Headless and link SecondBrain sync on Orion
            home_dir=${lib.escapeShellArg homeDirectory}
            ob_bin=${lib.escapeShellArg obExecutable}
            auth_token=${lib.escapeShellArg authToken}
            vault_path=${lib.escapeShellArg vaultPath}

            usage() {
              cat <<EOF
      Usage: host-setup-obsidian-sync [--status] [--upgrade] [--force] [--vault <name-or-id>]

      Install obsidian-headless into ~/.local, authenticate, link SecondBrain, and restart
      the obsidian-sync.service user unit on Orion.

      Options:
        --status              Check ob binary, auth token, vault path, and systemd unit
        --upgrade             Reinstall/upgrade obsidian-headless via npm into ~/.local
        --force               Re-run ob login and ob sync-setup even if already configured
        --vault <name-or-id>  Remote vault name or ID (skips interactive prompt)
        -h, --help            Show this help
      EOF
            }

            mode="setup"
            upgrade=false
            force=false
            vault_ref=""

            while [[ $# -gt 0 ]]; do
              case "$1" in
                -h|--help)
                  usage
                  exit 0
                  ;;
                --status)
                  mode="status"
                  shift
                  ;;
                --upgrade)
                  upgrade=true
                  shift
                  ;;
                --force)
                  force=true
                  shift
                  ;;
                --vault)
                  if [[ $# -lt 2 ]]; then
                    printf 'host-setup-obsidian-sync: missing value for --vault\n' >&2
                    exit 2
                  fi
                  vault_ref="$2"
                  shift 2
                  ;;
                *)
                  printf 'host-setup-obsidian-sync: unknown argument: %s\n' "$1" >&2
                  usage >&2
                  exit 2
                  ;;
              esac
            done

            check_prereqs() {
              local ok=0
              if [[ -x "$ob_bin" ]]; then
                printf 'ob binary: %s\n' "$ob_bin"
              else
                printf 'ob binary: missing (%s)\n' "$ob_bin"
                ok=1
              fi
              if [[ -s "$auth_token" ]]; then
                printf 'auth token: present (%s)\n' "$auth_token"
              else
                printf 'auth token: missing (%s)\n' "$auth_token"
                ok=1
              fi
              if [[ -d "$vault_path" ]]; then
                printf 'vault dir: present (%s)\n' "$vault_path"
              else
                printf 'vault dir: missing (%s)\n' "$vault_path"
                ok=1
              fi
              return "$ok"
            }

            if [[ "$mode" == "status" ]]; then
              rc=0
              check_prereqs || rc=1
              if [[ -x "$ob_bin" && -d "$vault_path" ]]; then
                "$ob_bin" sync-status --path "$vault_path" || rc=1
              fi
              systemctl --user status obsidian-sync.service --no-pager || true
              exit "$rc"
            fi

            if [[ ! -x "$ob_bin" || "$upgrade" == "true" ]]; then
              npm install --global --prefix "$home_dir/.local" obsidian-headless
            fi

            if [[ ! -s "$auth_token" || "$force" == "true" ]]; then
              "$ob_bin" login
            fi

            mkdir -p "$vault_path"

            needs_link=false
            if [[ "$force" == "true" || -n "$vault_ref" ]]; then
              needs_link=true
            elif ! "$ob_bin" sync-status --path "$vault_path" >/dev/null 2>&1; then
              needs_link=true
            fi

            if [[ "$needs_link" == "true" ]]; then
              if [[ -z "$vault_ref" ]]; then
                "$ob_bin" sync-list-remote
                read -r -p "Remote vault name or ID: " vault_ref
              fi
              if [[ -z "$vault_ref" ]]; then
                printf 'host-setup-obsidian-sync: no vault name or ID provided.\n' >&2
                exit 1
              fi
              "$ob_bin" sync-setup --vault "$vault_ref" --path "$vault_path"
            else
              printf 'Vault sync is already linked for %s (use --force to reconfigure).\n' "$vault_path"
            fi

            if systemctl --user cat obsidian-sync.service >/dev/null 2>&1; then
              systemctl --user reset-failed obsidian-sync.service 2>/dev/null || true
              systemctl --user restart obsidian-sync.service
              systemctl --user status obsidian-sync.service --no-pager || true
            fi
    '';
  };
in
{
  home-manager.users.${userName} = {
    home.packages = [ hostSetupObsidianSync ];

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
              maintenancePrompt
            ];
            StartLimitIntervalSec = 1800;
            StartLimitBurst = 2;
          };

          Service = orionContract.userServiceHardening // {
            Type = "oneshot";
            ExecStart = lib.getExe maintenanceRunner;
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
