{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  allHosts = {
    inherit
      neumann
      orion
      torvalds
      turing
      ;
  };
  rulePaths = [
    ".claude/CLAUDE.md"
    ".codex/AGENTS.md"
    ".gemini/AGENTS.md"
  ];
  orionCodexAgentsPath = ".local/state/codex/t3-orion/AGENTS.md";

  missingEntries =
    lib.concatLists (
      lib.mapAttrsToList (
        name: host:
        let
          hmFiles = host.config.home-manager.users.jungblee.home.file;
        in
        lib.concatMap (
          path: lib.optional (!(hmFiles.${path}.enable or false)) "${name}-missing-${path}"
        ) rulePaths
      ) allHosts
    )
    ++ lib.optional (
      !(orion.config.home-manager.users.jungblee.home.file.${orionCodexAgentsPath}.enable or false)
    ) "orion-missing-${orionCodexAgentsPath}";

  orionCodexAgentsSource =
    orion.config.home-manager.users.jungblee.home.file.${orionCodexAgentsPath}.source;
in
pkgs.runCommand "agent-reply-policy" { } ''
  ${
    if missingEntries == [ ] then
      ""
    else
      throw "Agent reply policy contract failed: ${lib.concatStringsSep ", " missingEntries}"
  }

  ${lib.concatMapStringsSep "\n" (
    host:
    let
      hmFiles = host.config.home-manager.users.jungblee.home.file;
      hostName = host.config.networking.hostName;
    in
    lib.concatMapStringsSep "\n" (path: ''
      if ! ${pkgs.diffutils}/bin/cmp -s \
        ${lib.escapeShellArg "${hmFiles.${path}.source}"} \
        ${../home/agent-reply-policy.md}; then
        echo "${hostName}: ${path} does not match home/agent-reply-policy.md" >&2
        exit 1
      fi
    '') rulePaths
  ) (builtins.attrValues allHosts)}

  if ! ${pkgs.diffutils}/bin/cmp -s \
    ${lib.escapeShellArg "${orionCodexAgentsSource}"} \
    ${../home/agent-reply-policy.md}; then
    echo "orion: ${orionCodexAgentsPath} does not match home/agent-reply-policy.md" >&2
    exit 1
  fi

  touch "$out"
''
