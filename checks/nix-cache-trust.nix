{
  pkgs,
  orion,
  neumann,
  torvalds,
  turing,
}:
let
  hosts = [
    orion
    neumann
    torvalds
    turing
  ];
in
# Cache hints must reach the daemon on the operator's first build, with no
# grant to whole groups or automatic acceptance of arbitrary flake settings.
assert builtins.all (
  host:
  let
    settings = host.config.nix.settings;
  in
  builtins.sort builtins.lessThan settings.trusted-users == [
    "jungblee"
    "root"
  ]
  && settings.require-sigs
  && !settings.accept-flake-config
) hosts;
pkgs.runCommand "nix-cache-trust-contract" { } ''
  touch "$out"
''
