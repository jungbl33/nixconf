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
    codexHomeRelative
    t3State
    mkSecondbrainMcpServer
    ;
  t3Database = "${t3State}/userdata/statev2.sqlite";
  activityCaptureSrc = ./.;

  # This tree is a private, retryable transport boundary. It is not semantic
  # memory and is never read as a substitute for the typed weekly ledger.
  activityRuntime = "${homeDirectory}/.local/state/t3code/orion/activity-capture";
  activityInbox = "${activityRuntime}/inbox";
  activityExportState = "${activityRuntime}/export-state.json";
  activityBridgeState = "${activityRuntime}/bridge-state.json";
  activityTransportLock = "${activityBridgeState}.lock";
  activityBatchCapacity = 512;

  secretaryPrompt = "${activityCaptureSrc}/weekly-secretary-synthesis.md";
  secretaryCodexProfileName = "weekly-secretary";
  secretaryCodexProfilePath = "${codexHome}/${secretaryCodexProfileName}.config.toml";
  secretaryCodexProfile =
    (pkgs.formats.toml { }).generate "secondbrain-weekly-secretary-codex-profile.toml"
      {
        approval_policy = "never";
        model_reasoning_effort = "high";
        mcp_servers.secondbrain = mkSecondbrainMcpServer {
          profile = "synthesizer";
          required = true;
          enabledTools = [
            "secondbrain_context"
            "secondbrain_activity_get"
            "secondbrain_activity_synthesis_apply"
          ];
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

  # `--provider codex` is the fallback default when an exported event omits
  # V2 `run.{created,updated}` `providerInstanceId` and V1 `providerName`.
  activityBridge = pkgs.writeShellApplication {
    name = "t3-orion-activity-bridge";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      export HOME=${lib.escapeShellArg homeDirectory}
      export PYTHONUTF8=1
      export TZ=Asia/Seoul

      exec ${lib.getExe pkgs.python3} ${activityCaptureSrc}/t3-activity-bridge.py \
        --inbox ${lib.escapeShellArg activityInbox} \
        --state ${lib.escapeShellArg activityBridgeState} \
        --lock ${lib.escapeShellArg activityTransportLock} \
        --secondbrain-cli ${lib.escapeShellArg secondbrainExecutable} \
        --vault-root ${lib.escapeShellArg vaultPath} \
        --secondbrain-state-root ${lib.escapeShellArg secondbrainState} \
        --provider codex \
        --manifest-capacity ${toString activityBatchCapacity} \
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

      exec ${lib.getExe pkgs.python3} ${activityCaptureSrc}/t3-sqlite-event-export.py \
        --database ${lib.escapeShellArg t3Database} \
        --inbox ${lib.escapeShellArg activityInbox} \
        --state ${lib.escapeShellArg activityExportState} \
        --lock ${lib.escapeShellArg activityTransportLock} \
        --limit ${toString activityBatchCapacity}
    '';
  };

  secretaryRunner = pkgs.writeShellApplication {
    name = "secondbrain-weekly-secretary";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      export HOME=${lib.escapeShellArg homeDirectory}
      export CODEX_HOME=${lib.escapeShellArg codexHome}
      export PYTHONUTF8=1
      export TZ=Asia/Seoul

      exec ${lib.getExe pkgs.python3} ${activityCaptureSrc}/weekly-secretary.py \
        --bridge-cli ${lib.escapeShellArg (lib.getExe activityBridge)} \
        --secondbrain-cli ${lib.escapeShellArg secondbrainExecutable} \
        --vault-root ${lib.escapeShellArg vaultPath} \
        --secondbrain-state-root ${lib.escapeShellArg secondbrainState} \
        --prompt-file ${lib.escapeShellArg secretaryPrompt} \
        --codex-bin ${lib.escapeShellArg (lib.getExe codexPackage)} \
        --codex-profile ${lib.escapeShellArg secretaryCodexProfileName} \
        --workspace ${lib.escapeShellArg conversationWorkspace} \
        --output-schema ${lib.escapeShellArg secretaryOutputSchema}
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
            StartLimitBurst = 10;
          };

          Service = orionContract.userServiceHardening // {
            Type = "oneshot";
            ExecCondition = "${lib.getExe activityBridge} --mode has-work";
            ExecStart = "${lib.getExe activityBridge} --mode run-capture --max-batches 4 --preflight-cmd ${lib.getExe secondbrainPreflight}";
            WorkingDirectory = conversationWorkspace;
            TimeoutStartSec = "5min";
            KillMode = "control-group";
            UMask = "0077";
          };
        };

        secondbrain-weekly-secretary = {
          Unit = {
            Description = "Synthesize human-readable weekly activity briefing and diary";
            ConditionFileIsExecutable = secondbrainExecutable;
            ConditionPathIsDirectory = [
              vaultPath
              conversationWorkspace
            ];
            ConditionPathExists = [
              "${codexHome}/auth.json"
              "${codexHome}/config.toml"
              secretaryCodexProfilePath
            ];
            StartLimitIntervalSec = 3600;
            StartLimitBurst = 5;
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
            # The structured result may contain private synthesis prose.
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

      paths.secondbrain-activity-capture = {
        Unit.Description = "Notice projected T3 orchestration messages";
        Path = {
          # Edge-triggered directory changes wake capture on newly projected
          # inbox files without level-retriggering in a tight loop when exit-75
          # backpressure leaves deferred files for the 2-minute retry timer.
          PathChanged = activityInbox;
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
