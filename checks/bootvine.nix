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
assert builtins.elem torvalds.config.services.bootvine.package
  torvalds.config.environment.systemPackages;
pkgs.runCommand "bootvine-contract" { } ''
  touch "$out"
''
