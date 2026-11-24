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
assert builtins.all (
  host:
  let
    cfg = host.config;
  in
  cfg.services.bootvine.enable
  && cfg.services.bootvine.package.outPath == pkgs.bootvine.outPath
  && builtins.elem "sysinit.target" cfg.systemd.services.bootvine.wantedBy
  && builtins.elem "sysinit.target" cfg.boot.initrd.systemd.services.bootvine.wantedBy
  && builtins.elem "shutdown.target" cfg.systemd.services.bootvine-shutdown.wantedBy
  && !cfg.boot.plymouth.enable
) workstations;
assert !(orion.config.services.bootvine.enable or false);
assert builtins.elem torvalds.config.services.bootvine.package
  torvalds.config.environment.systemPackages;
pkgs.runCommand "bootvine-contract" { } ''
  touch "$out"
''
