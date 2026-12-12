{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  expectedPolicy = ../home/agent-reply-policy.md;
  sharedRulePaths = [
    ".claude/CLAUDE.md"
    ".codex/AGENTS.md"
    ".gemini/AGENTS.md"
  ];
  projections =
    lib.concatMap
      (
        host:
        let
          hostName = host.config.networking.hostName;
          hmFiles = host.config.home-manager.users.jungblee.home.file;
          paths =
            sharedRulePaths ++ lib.optional (hostName == "orion") ".local/state/codex/t3-orion/AGENTS.md";
        in
        map (path: {
          inherit hostName path;
          file = hmFiles.${path} or null;
        }) paths
      )
      [
        neumann
        orion
        torvalds
        turing
      ];

  missing = map (entry: "${entry.hostName}:${entry.path}") (
    builtins.filter (
      entry: entry.file == null || !entry.file.enable || (entry.file.target or null) != entry.path
    ) projections
  );
in
assert lib.assertMsg (
  missing == [ ]
) "Missing agent reply policy projections: ${lib.concatStringsSep ", " missing}";
pkgs.runCommand "agent-reply-policy" { } ''
  ${lib.concatMapStringsSep "\n" (entry: ''
    if ! ${pkgs.diffutils}/bin/cmp -s \
      ${lib.escapeShellArg "${entry.file.source}"} \
      ${expectedPolicy}; then
      echo "${entry.hostName}: ${entry.path} does not match home/agent-reply-policy.md" >&2
      exit 1
    fi
  '') projections}
  touch "$out"
''
