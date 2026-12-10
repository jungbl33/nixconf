{ codexPackage }:
{ lib, pkgs, ... }:

let
  orionContract = import ../secondbrain/contract.nix { inherit lib; };
  inherit (orionContract)
    userName
    homeDirectory
    vaultPath
    secondbrainExecutable
    secondbrainState
    conversationWorkspace
    codexHome
    t3State
    ;
  t3Database = "${t3State}/userdata/statev2.sqlite";

  # This tree is a private, retryable transport boundary. It is not semantic
  # memory and is never read as a substitute for the typed weekly ledger.
  activityRuntime = "${homeDirectory}/.local/state/t3code/orion/activity-capture";
  activityInbox = "${activityRuntime}/inbox";
  activityExportState = "${activityRuntime}/export-state.json";
  activityBridgeState = "${activityRuntime}/bridge-state.json";
  activityTransportLock = "${activityBridgeState}.lock";
  activityBatchCapacity = 512;
  inspectionValidJq = ''
    .schema == "t3.activity-bridge-inspection.v1"
    and (.capture_actionable | type == "boolean")
    and (.more_input | type == "boolean")
    and (.ready_count | type == "number")
    and (.ready_count | floor) == .ready_count
    and .ready_count >= 0
  '';

  secretaryPrompt = ./weekly-secretary-synthesis.md;
  codexHomeRelative = lib.removePrefix "${homeDirectory}/" codexHome;
  secretaryCodexProfileName = "weekly-secretary";
  secretaryCodexProfilePath = "${codexHome}/${secretaryCodexProfileName}.config.toml";
  secretaryCodexProfile =
    (pkgs.formats.toml { }).generate "secondbrain-weekly-secretary-codex-profile.toml"
      {
        approval_policy = "never";
        model_reasoning_effort = "high";
        mcp_servers.secondbrain = {
          command = secondbrainExecutable;
          args = [
            "mcp"
            "--vault-root"
            vaultPath
            "--state-root"
            secondbrainState
            "--profile"
            "synthesizer"
          ];
          default_tools_approval_mode = "approve";
          enabled_tools = [
            "secondbrain_context"
            "secondbrain_activity_get"
            "secondbrain_activity_synthesis_apply"
          ];
          required = true;
          startup_timeout_sec = 15;
          tool_timeout_sec = 120;
        };
      };
  secretaryOutputSchema = pkgs.writeText "secondbrain-weekly-secretary-output.schema.json" (
    builtins.toJSON {
      type = "object";
      properties = {
        status = {
          type = "string";
          enum = [
            "no-op"
            "applied"
            "needs-review"
          ];
        };
        processed_owners = {
          type = "array";
          items = {
            type = "string";
            pattern = "^Logs/[0-9]{4}/W[0-9]{2}\\.md$";
          };
        };
        summary = {
          type = "string";
          minLength = 1;
        };
      };
      required = [
        "status"
        "processed_owners"
        "summary"
      ];
      additionalProperties = false;
    }
  );

  # Both independent services call the mutable canonical checkout directly.
  # Pin only the Python entry/import closure they execute; the wider vault and
  # unrelated skills remain outside this transport preflight.
  secondbrainPreflight = pkgs.writeShellApplication {
    name = "secondbrain-activity-runtime-preflight";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
    ];
    text = ''
      test -d ${lib.escapeShellArg vaultPath}
      test -x ${lib.escapeShellArg secondbrainExecutable}

      ${orionContract.checkBlobHelper}
      ${orionContract.mkCheckBlobLines orionContract.coreBlobs}
    '';
  };

  activityBridge = pkgs.writeShellApplication {
    name = "t3-orion-activity-bridge";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      export HOME=${lib.escapeShellArg homeDirectory}
      export PYTHONUTF8=1
      export TZ=Asia/Seoul

      exec ${lib.getExe pkgs.python3} ${./t3-activity-bridge.py} \
        --inbox ${lib.escapeShellArg activityInbox} \
        --state ${lib.escapeShellArg activityBridgeState} \
        --lock ${lib.escapeShellArg activityTransportLock} \
        --secondbrain-cli ${lib.escapeShellArg secondbrainExecutable} \
        --vault-root ${lib.escapeShellArg vaultPath} \
        --secondbrain-state-root ${lib.escapeShellArg secondbrainState} \
        --provider codex \
        "$@"
    '';
  };

  activityExporter = pkgs.writeShellApplication {
    name = "t3-orion-sqlite-event-export";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      export HOME=${lib.escapeShellArg homeDirectory}
      export PYTHONUTF8=1
      export TZ=Asia/Seoul

      exec ${lib.getExe pkgs.python3} ${./t3-sqlite-event-export.py} \
        --database ${lib.escapeShellArg t3Database} \
        --inbox ${lib.escapeShellArg activityInbox} \
        --state ${lib.escapeShellArg activityExportState} \
        --lock ${lib.escapeShellArg activityTransportLock} \
        --limit ${toString activityBatchCapacity}
    '';
  };

  activityAudit = pkgs.writeShellApplication {
    name = "t3-orion-activity-audit";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      export HOME=${lib.escapeShellArg homeDirectory}
      export PYTHONUTF8=1
      export TZ=Asia/Seoul

      phase="''${1:?audit phase is required}"
      inspection="$(cat)"
      printf '%s\n' "$inspection" \
        | jq -e \
            '(${inspectionValidJq})
             and (.manifest_complete | type == "boolean")
             and (.more_input == (.manifest_complete | not))
             and .manifest_capacity == ${toString activityBatchCapacity}
             and (.has_work | type == "boolean")
             and (.capture_actionable == (.ready_count > 0))
             and (.source_events | type == "array")
             and .source_event_count == (.source_events | length)
             and .source_event_count <= .manifest_capacity
             and ([.source_events[]
                   | select((keys | sort) != ["event_id", "occurred_at"])]
                  | length) == 0
             and ([.source_events[].event_id] | unique | length)
                 == .source_event_count' \
          >/dev/null
      source_events="$(printf '%s\n' "$inspection" | jq -c '.source_events')"
      audit_now="$(date --iso-8601=seconds)"
      audit_id="orion-activity:$phase:$BASHPID:$(date +%s%N)"
      response="$(
        jq -cn \
          --arg request_id "activity-audit-call-$audit_id" \
          --arg audit_id "$audit_id" \
          --arg now "$audit_now" \
          --argjson source_events "$source_events" \
          '{
            schema: "secondbrain.request.v1",
            request_id: $request_id,
            operation: "activity.audit",
            arguments: {
              audit_id: $audit_id,
              source: "t3",
              source_events: $source_events,
              now: $now,
              timezone: "Asia/Seoul"
            }
          }' \
          | ${lib.escapeShellArg secondbrainExecutable} call \
              --vault-root ${lib.escapeShellArg vaultPath} \
              --state-root ${lib.escapeShellArg secondbrainState}
      )"
      printf '%s\n' "$response" \
        | jq -e \
            '.ok == true
             and .operation == "activity.audit"
             and .result.status == "audited"
             and (.result.checked_owners | type == "array")
             and (.result.attention_owners | type == "array")
             and (.result.capture_gap_owners | type == "array")
             and (.result.synthesis_stale_owners | type == "array")
             and (.result.attention_owner_count | type == "number")
             and (.result.attention_owners_truncated | type == "boolean")' \
          >/dev/null
      printf '%s\n' "$response"
    '';
  };

  activityCaptureRunner = pkgs.writeShellApplication {
    name = "t3-orion-activity-capture";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      # One service start handles at most four complete 512-identity batches;
      # TimeoutStartSec below is the independent wall-clock bound. State and
      # the exporter cursor remain durable at every frontier.
      max_batches=4
      batch_count=0
      captured_total=0
      preflight_done=false

      while test "$batch_count" -lt "$max_batches"; do
        # Admission is durable before the audit. `source_events` is the exact
        # admitted batch even when later raw input makes manifest_complete
        # false. The batch remains present until each typed capture ACK.
        pre_inspection="$(${lib.getExe activityBridge} --mode prepare)"
        printf '%s\n' "$pre_inspection" \
          | jq -e '${inspectionValidJq}' >/dev/null
        action_flags="$(printf '%s\n' "$pre_inspection" \
          | jq -r '[(.capture_actionable | tostring), (.more_input | tostring)] | join(" ")')"
        read -r capture_actionable more_input <<<"$action_flags"

        if test "$capture_actionable" = false && test "$more_input" = false; then
          # Streaming deltas only update private reconstruction state. Avoid
          # two typed audits per delta; the timer wakes pending exchanges so
          # prepare can turn an expired one into ready work later.
          jq -cn \
            --argjson batches "$batch_count" \
            --argjson captured "$captured_total" \
            --argjson inspection "$pre_inspection" \
            '{status: (if $captured > 0 then "captured" else "prepared" end),
              batches: $batches, captured_exchanges: $captured,
              inspection: $inspection}'
          exit 0
        fi

        if test "$preflight_done" = false; then
          ${lib.getExe secondbrainPreflight}
          preflight_done=true
        fi
        printf '%s\n' "$pre_inspection" \
          | ${lib.getExe activityAudit} "pre-capture-$batch_count" >/dev/null

        capture_status=0
        capture_report=""
        # Capture only the already prepared/audited state. A racing inbox file
        # remains raw for the next loop/path wake-up and cannot cross the ACK
        # boundary without first appearing in a pre-audit manifest.
        if capture_report="$(${lib.getExe activityBridge} --mode capture)"; then
          :
        else
          capture_status=$?
          if test "$capture_status" -ne 75; then
            exit "$capture_status"
          fi
        fi

        post_inspection="$(${lib.getExe activityBridge} --mode inspect)"
        post_audit="$(printf '%s\n' "$post_inspection" \
          | ${lib.getExe activityAudit} "post-capture-$batch_count")"
        if test "$capture_status" -ne 0; then
          printf '%s\n' "$post_audit" >&2
          exit "$capture_status"
        fi

        captured_this="$(printf '%s\n' "$capture_report" \
          | jq -er '.captured_exchanges
                    | select(type == "number" and floor == . and . >= 0)')"
        captured_total=$((captured_total + captured_this))
        batch_count=$((batch_count + 1))
        post_action_flags="$(printf '%s\n' "$post_inspection" \
          | jq -r '[(.more_input | tostring), (.capture_actionable | tostring)] | join(" ")')"
        read -r post_more_input post_actionable <<<"$post_action_flags"

        if test "$post_more_input" = false && test "$post_actionable" = false; then
          jq -cn \
            --argjson batches "$batch_count" \
            --argjson captured "$captured_total" \
            --argjson inspection "$post_inspection" \
            '{status: "captured", batches: $batches,
              captured_exchanges: $captured, inspection: $inspection}'
          exit 0
        fi
        if test "$captured_this" -eq 0; then
          # A full batch of still-active pending exchanges cannot make room for
          # later input yet. Preserve it and let the bounded retry timer wake it.
          printf '%s\n' "$post_audit" >&2
          exit 75
        fi
      done

      # Work beyond the explicit batch bound remains durable and visible. A
      # nonzero temporary-failure status asks systemd's timer/path to resume it.
      final_inspection="$(${lib.getExe activityBridge} --mode inspect)"
      if printf '%s\n' "$final_inspection" \
        | jq -e '.more_input == true or .capture_actionable == true' >/dev/null; then
        printf '%s\n' "$final_inspection" >&2
        exit 75
      fi
      jq -cn \
        --argjson batches "$batch_count" \
        --argjson captured "$captured_total" \
        --argjson inspection "$final_inspection" \
        '{status: "captured", batches: $batches,
          captured_exchanges: $captured, inspection: $inspection}'
    '';
  };

  activityWorkPending = pkgs.writeShellApplication {
    name = "t3-orion-activity-work-pending";
    runtimeInputs = [ ];
    text = ''
      # Keep filesystem/state validation and the pending inactivity deadline
      # in the bridge's single contract. Pending exchanges intentionally count
      # as work so the retry timer eventually finalizes an interrupted turn.
      work_status=0
      if ${lib.getExe activityBridge} --mode has-work; then
        exit 0
      else
        work_status=$?
      fi
      if test "$work_status" -eq 1; then
        exit 1
      fi
      # systemd treats ExecCondition 1..254 as a clean skip. Map malformed or
      # unsafe bridge state to 255 so the unit visibly fails instead.
      exit 255
    '';
  };

  secretaryRunner = pkgs.writeShellApplication {
    name = "secondbrain-weekly-secretary";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      export HOME=${lib.escapeShellArg homeDirectory}
      export CODEX_HOME=${lib.escapeShellArg codexHome}
      export PYTHONUTF8=1
      export TZ=Asia/Seoul

      test -x ${lib.escapeShellArg secondbrainExecutable}
      test -f ${lib.escapeShellArg secretaryPrompt}
      test ! -L ${lib.escapeShellArg secretaryPrompt}

      now="$(date --iso-8601=seconds)"
      current_owner="$(date --date="$now" '+Logs/%G/W%V.md')"
      previous_owner="$(date --date="$now - 7 days" '+Logs/%G/W%V.md')"
      attention_limit=32
      dirty_owners=()
      review_owners=()

      audit_activity() {
        local phase="$1"
        ${lib.getExe activityBridge} --mode inspect \
          | ${lib.getExe activityAudit} "$phase"
      }

      get_activity() {
        local owner="$1"
        local purpose="$2"
        jq -cn \
          --arg request_id "secretary-$purpose-''${owner//\//_}" \
          --arg owner "$owner" \
          --arg now "$now" \
          '{
            schema: "secondbrain.request.v1",
            request_id: $request_id,
            operation: "activity.get",
            arguments: {
              owner: $owner,
              now: $now,
              timezone: "Asia/Seoul",
              max_events: 200,
              max_chars: 64000
            }
          }' \
        | ${lib.escapeShellArg secondbrainExecutable} call \
            --vault-root ${lib.escapeShellArg vaultPath} \
            --state-root ${lib.escapeShellArg secondbrainState}
      }

      # Capture already ran as a service precondition. This current-manifest
      # audit discovers canonical ledger owners without trusting filenames or
      # treating weekly prose as an owner inventory.
      pre_audit="$(audit_activity pre-synthesis)"

      # `checked_owners` is the full informational history, not a scheduling
      # inventory. Bound only owners needing attention: capture gaps are held
      # out of synthesis, while stale projections join current/prior probes.
      owner_inventory="$(jq -cn \
            --argjson audit "$pre_audit" \
            --arg current "$current_owner" \
            --arg previous "$previous_owner" \
            --argjson limit "$attention_limit" \
            '($audit.result.attention_owners | unique | sort) as $attention
             | (if ($attention | length) > $limit
                then $attention[-$limit:] else $attention end) as $selected
             | ($audit.result.capture_gap_owners | unique) as $gaps
             | ($audit.result.synthesis_stale_owners | unique) as $stale
             | [$gaps[] | select(. as $owner | $selected | index($owner))] as $capture_gaps
             | {
                 owners: (([$stale[] | select(. as $owner
                   | $selected | index($owner))] + [$previous, $current]
                   | unique | sort) - $capture_gaps),
                 capture_gaps: $capture_gaps,
                 omitted: ([$audit.result.attention_owner_count - $limit, 0] | max),
                 truncated: ($audit.result.attention_owners_truncated
                   or $audit.result.attention_owner_count > $limit)
               }')"
      owners_json="$(printf '%s\n' "$owner_inventory" | jq -c '.owners')"
      attention_truncated="$(printf '%s\n' "$owner_inventory" | jq -r '.truncated')"
      omitted_attention_count="$(printf '%s\n' "$owner_inventory" | jq -r '.omitted')"
      mapfile -t candidate_owners < <(printf '%s\n' "$owners_json" | jq -r '.[]')
      mapfile -t review_owners < <(printf '%s\n' "$owner_inventory" \
        | jq -r '.capture_gaps[]')

      for owner in "''${candidate_owners[@]}"; do
        if activity="$(get_activity "$owner" preflight)"; then
          :
        else
          read_status=$?
          if ! printf '%s\n' "$activity" \
            | jq -e '.ok == true and .exit_code == 6 and (.result.diagnostics | length > 0)' \
              >/dev/null; then
            printf '%s\n' "$activity" >&2
            exit "$read_status"
          fi
        fi
        if printf '%s\n' "$activity" \
          | jq -e '.result.diagnostics | length > 0' \
            >/dev/null; then
          review_owners+=("$owner")
        elif printf '%s\n' "$activity" \
          | jq -e '.result.exists == true and .result.dirty == true and (.result.event_count > 0)' \
            >/dev/null; then
          dirty_owners+=("$owner")
        fi
      done

      if test "''${#dirty_owners[@]}" -eq 0; then
        audit_activity post-synthesis >/dev/null
        if test "''${#review_owners[@]}" -eq 0 && test "$attention_truncated" = false; then
          jq -cn '{
            status: "no-op",
            processed_owners: [],
            summary: "No bounded weekly ledger has unsynthesized activity evidence."
          }'
        else
          review_json="$(printf '%s\n' "''${review_owners[@]}" \
            | jq -Rsc 'split("\n") | map(select(length > 0))')"
          jq -cn \
            --argjson review "$review_json" \
            --argjson omitted "$omitted_attention_count" \
            --argjson truncated "$attention_truncated" \
            --argjson limit "$attention_limit" '{
            status: "needs-review",
            processed_owners: [],
            summary: (
              if (($review | length) > 0 and $omitted > 0) then
                "Weekly diagnostics require review for " + ($review | join(", "))
                + "; the " + ($limit | tostring) + "-owner attention bound also omitted "
                + ($omitted | tostring) + " older attention owner(s)."
              elif (($review | length) > 0 and $truncated) then
                "Weekly diagnostics require review for " + ($review | join(", "))
                + "; upstream activity audit truncated attention owners."
              elif (($review | length) > 0) then
                "Weekly diagnostics require review for " + ($review | join(", ")) + "."
              elif ($omitted > 0) then
                "The weekly scan is clean, but the " + ($limit | tostring) + "-owner attention bound omitted "
                + ($omitted | tostring) + " older attention owner(s)."
              else
                "The weekly scan is clean, but upstream activity audit truncated attention owners."
              end
            )
          }'
        fi
        exit 0
      fi

      dirty_owners_json="$(printf '%s\n' "''${dirty_owners[@]}" | jq -Rsc 'split("\n") | map(select(length > 0))')"
      review_owners_json="$(printf '%s\n' "''${review_owners[@]}" | jq -Rsc 'split("\n") | map(select(length > 0))')"
      prompt="$(jq -Rs \
        --arg now "$now" \
        --arg owners_json "$dirty_owners_json" \
        --arg review_owners_json "$review_owners_json" \
        --arg truncated "$attention_truncated" \
        --arg omitted "$omitted_attention_count" \
        'split("@@NOW@@") | join($now)
         | split("@@OWNERS_JSON@@") | join($owners_json)
         | split("@@REVIEW_OWNERS_JSON@@") | join($review_owners_json)
         | split("@@ATTENTION_TRUNCATED@@") | join($truncated)
         | split("@@OMITTED_ATTENTION_COUNT@@") | join($omitted)' \
        ${lib.escapeShellArg secretaryPrompt})"

      runtime_dir="''${XDG_RUNTIME_DIR:?}/secondbrain-weekly-secretary"
      install -d -m 0700 "$runtime_dir"
      output="$(mktemp "$runtime_dir/result.XXXXXX.json")"
      trap 'rm -f "$output"' EXIT

      # Codex silently ignores a missing `-p` profile file and falls back to base
      # `config.toml`; verify the synthesizer profile exists before invoking it.
      test -f ${lib.escapeShellArg secretaryCodexProfilePath}

      ${lib.getExe codexPackage} \
        --strict-config \
        -p ${lib.escapeShellArg secretaryCodexProfileName} \
        exec \
        --ephemeral \
        -C ${lib.escapeShellArg conversationWorkspace} \
        -s read-only \
        --output-schema ${secretaryOutputSchema} \
        --output-last-message "$output" \
        "$prompt"

      jq -e \
        '(.status == "no-op" or .status == "applied" or .status == "needs-review")
         and (.processed_owners | type == "array")
         and ((.processed_owners | unique | length) == (.processed_owners | length))
         and (.status != "no-op" or (.processed_owners | length) == 0)
         and (.summary | length > 0)' \
        "$output" >/dev/null
      jq -e --argjson candidates "$dirty_owners_json" \
        '([.processed_owners[] | select(. as $owner | $candidates | index($owner) | not)] | length) == 0' \
        "$output" >/dev/null
      output_status="$(jq -r '.status' "$output")"
      if { test "''${#review_owners[@]}" -gt 0 || test "$attention_truncated" = true; } \
        && test "$output_status" = applied; then
        echo "Secretary reported full application despite a bounded review condition." >&2
        exit 1
      fi
      if test "$output_status" = applied; then
        jq -e --argjson candidates "$dirty_owners_json" \
          '(.processed_owners | sort) == ($candidates | sort)' \
          "$output" >/dev/null
      fi

      # Every claimed application is accepted only after the typed ledger says
      # that exact owner is clean. This is transaction readback, not a broad
      # vault test.
      mapfile -t processed_owners < <(jq -r '.processed_owners[]' "$output")
      for owner in "''${processed_owners[@]}"; do
        get_activity "$owner" readback \
          | jq -e '.result.exists == true and .result.dirty == false and (.result.diagnostics | length == 0)' \
            >/dev/null
      done
      if test "$output_status" = no-op; then
        # A concurrent worker may have cleaned a candidate after preflight;
        # otherwise no-op is not accepted for a ledger known to be dirty.
        for owner in "''${dirty_owners[@]}"; do
          get_activity "$owner" noop-readback \
            | jq -e '.result.exists == true and .result.dirty == false and (.result.diagnostics | length == 0)' \
              >/dev/null
        done
      fi

      audit_activity post-synthesis >/dev/null

      jq -c . "$output"
    '';
  };
in
{
  home-manager.users.${userName} = {
    home.file."${codexHomeRelative}/${secretaryCodexProfileName}.config.toml".source =
      secretaryCodexProfile;

    systemd.user = {
      tmpfiles.rules = [
        "d ${activityRuntime} 0700 - - -"
        "d ${activityInbox} 0700 - - -"
      ];

      services = {
        t3-activity-export = {
          Unit = {
            Description = "Project T3 SQLite events into the private activity inbox";
            StartLimitIntervalSec = 300;
            StartLimitBurst = 10;
          };

          Service = orionContract.userServiceHardening // {
            Type = "oneshot";
            ExecStart = lib.getExe activityExporter;
            TimeoutStartSec = "1min";
            KillMode = "control-group";
            UMask = "0077";
            Nice = 10;
            IOSchedulingClass = "idle";
          };
        };

        secondbrain-activity-capture = {
          Unit = {
            Description = "Drain private T3 exchanges into the typed weekly activity ledger";
            Wants = [ "t3-activity-export.service" ];
            After = [ "t3-activity-export.service" ];
            ConditionFileIsExecutable = secondbrainExecutable;
            ConditionPathIsDirectory = [
              activityInbox
              vaultPath
            ];
            StartLimitIntervalSec = 300;
            # A level-active inbox path may wake this bounded runner repeatedly
            # while a durable backlog drains. Allow that modest burst without
            # weakening the five-minute safety window.
            StartLimitBurst = 30;
          };

          Service = orionContract.userServiceHardening // {
            Type = "oneshot";
            ExecCondition = lib.getExe activityWorkPending;
            ExecStart = lib.getExe activityCaptureRunner;
            WorkingDirectory = conversationWorkspace;
            TimeoutStartSec = "5min";
            KillMode = "control-group";
            UMask = "0077";
          };
        };

        secondbrain-weekly-secretary = {
          Unit = {
            Description = "Synthesize human-readable weekly activity briefing and diary";
            ConditionPathExists = [
              "${codexHome}/auth.json"
              "${codexHome}/config.toml"
              secretaryCodexProfilePath
            ];
          };

          Service = orionContract.userServiceHardening // {
            Type = "oneshot";
            # Start the real bounded units through systemd so path/timer races
            # coalesce. A failed prerequisite fails this service and its normal
            # restart catches up instead of waiting for the next daily cue.
            ExecStartPre = [
              (lib.getExe secondbrainPreflight)
              "${pkgs.systemd}/bin/systemctl --user start --wait t3-activity-export.service secondbrain-activity-capture.service"
            ];
            ExecStart = lib.getExe secretaryRunner;
            WorkingDirectory = conversationWorkspace;
            Restart = "on-failure";
            RestartSec = 300;
            TimeoutStartSec = "20min";
            KillMode = "control-group";
            UMask = "0077";
          };
        };
      };

      paths.secondbrain-activity-capture = {
        Unit.Description = "Notice projected T3 orchestration messages";
        Path = {
          PathExistsGlob = "${activityInbox}/*.json";
          Unit = "secondbrain-activity-capture.service";
        };
        Install.WantedBy = [ "paths.target" ];
      };

      timers = {
        secondbrain-activity-capture = {
          Unit.Description = "Poll T3 activity and retry durable capture state";
          Timer = {
            # The source reader is pulled in before each capture. Polling avoids
            # a restart storm on the live SQLite WAL while also waking retry state
            # and pending exchanges whose inactivity deadline has elapsed.
            OnCalendar = "*-*-* *:0/2:00";
            Persistent = true;
            RandomizedDelaySec = "10s";
            AccuracySec = "15s";
            Unit = "secondbrain-activity-capture.service";
          };
          Install.WantedBy = [ "timers.target" ];
        };

        secondbrain-weekly-secretary = {
          Unit.Description = "Run the soft daily weekly-secretary wake-up";
          Timer = {
            # This is a non-authoritative maintenance cue, not a TaskNotes
            # schedule, due time, completion claim, or work-time observation.
            OnCalendar = "*-*-* 21:30:00";
            Persistent = true;
            RandomizedDelaySec = "45m";
            AccuracySec = "1m";
            Unit = "secondbrain-weekly-secretary.service";
          };
          Install.WantedBy = [ "timers.target" ];
        };
      };
    };
  };
}
