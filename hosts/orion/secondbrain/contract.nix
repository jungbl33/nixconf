{ lib }:
let
  userName = "jungblee";
  homeDirectory = "/home/${userName}";
  vaultPath = "${homeDirectory}/Projects/SecondBrain";
  secondbrainExecutable = "${vaultPath}/secondbrain";
  secondbrainState = "${homeDirectory}/.local/state/secondbrain/orion-v1";
  t3StateRelative = ".local/state/t3code/orion";
  codexHomeRelative = ".local/state/codex/t3-orion";

  coreBlobs = [
    {
      path = "secondbrain";
      sha1 = "2989d2d47084e5c61b455bae193540be0a7b1810";
    }
    {
      path = "Extras/SecondBrain/__init__.py";
      sha1 = "9a8ca1c62ae1e61faab49ed9c00ef061277c91f9";
    }
    {
      path = "Extras/SecondBrain/activity.py";
      sha1 = "1ac81ed843de961121083ad30479fd2f1070775c";
    }
    {
      path = "Extras/SecondBrain/cli.py";
      sha1 = "64b6afd1c23065297017a4cb43c24f5c8cc2ec68";
    }
    {
      path = "Extras/SecondBrain/core.py";
      sha1 = "5136a54c103e447b02ab05a4d9c23fe141c14681";
    }
    {
      path = "Extras/SecondBrain/mcp.py";
      sha1 = "0ae8bd572b3e572a69fef90099d8e604655becd6";
    }
    {
      path = "Extras/SecondBrain/memory.py";
      sha1 = "af16a4f3ce8a7c91bec49a37b5af7c1568192466";
    }
    {
      path = "Extras/TaskNotes/evidence.py";
      sha1 = "994207ddf7308a2f8222dad5bad36af71fc32136";
    }
  ];

  vaultLintBlob = {
    path = ".agents/skills/secondbrain-vault-lint/scripts/audit_vault.py";
    sha1 = "1549549cae292dd239a899227d834247ed5e7e4f";
  };

  maintenancePromptBlob = {
    path = "Extras/SecondBrain/maintenance-prompt.md";
    sha1 = "75c621c0d748703302733f1f8a318ec3e37276da";
  };

  t3ExtraBlobs = [
    vaultLintBlob
    {
      path = ".agents/skills/tasknotes/SKILL.md";
      sha1 = "9d65cdb3cc19428ddafe39a3e8e3a98bebebbef5";
    }
    {
      path = ".agents/skills/tasknotes/agents/openai.yaml";
      sha1 = "c68d785baf93280ffcb0f9200342e775e4bb5e20";
    }
    {
      path = ".optmem/memo";
      sha1 = "8e862c571afdb6fb98e481f30af19e0a21ea5435";
    }
  ];
in
{
  inherit
    userName
    homeDirectory
    vaultPath
    coreBlobs
    secondbrainExecutable
    secondbrainState
    t3StateRelative
    codexHomeRelative
    ;

  tasknotesSkill = "${vaultPath}/.agents/skills/tasknotes";
  maintenancePrompt = "${vaultPath}/${maintenancePromptBlob.path}";
  t3State = "${homeDirectory}/${t3StateRelative}";
  codexHome = "${homeDirectory}/${codexHomeRelative}";
  conversationWorkspace = "${homeDirectory}/.local/share/t3code/workspaces/conversation";
  codexAuth = "${homeDirectory}/.codex/auth.json";

  mkSecondbrainMcpServer =
    {
      profile,
      enabledTools,
      required,
    }:
    {
      command = secondbrainExecutable;
      args = [
        "mcp"
        "--vault-root"
        vaultPath
        "--state-root"
        secondbrainState
        "--profile"
        profile
      ];
      default_tools_approval_mode = "approve";
      enabled_tools = enabledTools;
      inherit required;
      startup_timeout_sec = 15;
      tool_timeout_sec = 120;
    };

  maintenanceBlobs = coreBlobs ++ [
    vaultLintBlob
    maintenancePromptBlob
  ];
  t3Blobs = coreBlobs ++ t3ExtraBlobs;

  mkCheckBlobLines =
    blobs:
    lib.concatMapStringsSep "\n" (
      blob: "check_blob ${lib.escapeShellArg blob.path} ${lib.escapeShellArg blob.sha1}"
    ) blobs;

  checkBlobHelper = ''
    check_blob() {
      local relative_path="$1"
      local expected="$2"
      local absolute_path=${lib.escapeShellArg vaultPath}/"$relative_path"
      if [[ -L "$absolute_path" || ! -f "$absolute_path" ]]; then
        printf 'secondbrain-preflight: missing or non-regular pinned blob: %s\n' "$relative_path" >&2
        return 1
      fi
      local actual=""
      actual="$(git hash-object "$absolute_path")"
      if [[ "$actual" != "$expected" ]]; then
        printf 'secondbrain-preflight: blob SHA-1 mismatch for %s (expected %s, got %s)\n' \
          "$relative_path" "$expected" "$actual" >&2
        return 1
      fi
    }
  '';

  # Per-user systemd services that do not invoke OpenSSH host includes can keep
  # full mount/kernel hardening inside their user namespace.
  userServiceHardening = {
    LockPersonality = true;
    NoNewPrivileges = true;
    PrivateTmp = true;
    ProtectControlGroups = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    RestrictSUIDSGID = true;
  };
}
