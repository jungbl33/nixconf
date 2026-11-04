{
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  getUserEnv = import ./user-env.nix { inherit lib; };
  expectedPolicy = ../home/agent-reply-policy.md;
  expectedSource = "${expectedPolicy}";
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
          userEnv = getUserEnv host;
          shared = map (path: {
            inherit hostName path;
            file = userEnv.file path;
            expectedTarget = if userEnv.isHjem then "${userEnv.homeDirectory}/${path}" else path;
          }) sharedRulePaths;
          t3Projection = lib.optional (hostName == "orion") {
            inherit hostName;
            path = ".local/state/codex/t3-orion/AGENTS.md";
            file = userEnv.xdgStateFile "codex/t3-orion/AGENTS.md";
            expectedTarget =
              if userEnv.isHjem then
                "${userEnv.xdgStateDir}/codex/t3-orion/AGENTS.md"
              else
                ".local/state/codex/t3-orion/AGENTS.md";
          };
        in
        shared ++ t3Projection
      )
      [
        neumann
        orion
        torvalds
        turing
      ];

  missing = map (entry: "${entry.hostName}:${entry.path}") (
    builtins.filter (
      entry:
      entry.file == null || !entry.file.enable || (entry.file.target or null) != entry.expectedTarget
    ) projections
  );
  distinctSources = lib.unique (
    map (entry: "${entry.file.source}") (
      builtins.filter (entry: "${entry.file.source}" != expectedSource) projections
    )
  );
in
assert lib.assertMsg (
  missing == [ ]
) "Missing agent reply policy projections: ${lib.concatStringsSep ", " missing}";
pkgs.runCommand "agent-reply-policy" { } ''
  ${lib.concatMapStringsSep "\n" (src: ''
    if ! ${pkgs.diffutils}/bin/cmp -s ${lib.escapeShellArg src} ${expectedPolicy}; then
      echo "Agent reply policy source ${src} differs from home/agent-reply-policy.md" >&2
      exit 1
    fi
  '') distinctSources}
  touch "$out"
''
