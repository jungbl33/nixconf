{
  pkgs,
  orion,
  neumann,
  torvalds,
  turing,
}:
let
  workstations = [
    neumann
    torvalds
    turing
  ];
in
assert builtins.all (host: host.config.services.bootvine.enable) workstations;
assert !(orion.config.services.bootvine.enable or false);
pkgs.runCommand "bootvine-contract" { } ''
  touch "$out"
''
