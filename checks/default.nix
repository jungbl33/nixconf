{
  pkgs,
  orion,
  neumann,
  torvalds,
  turing,
  grimoireHome,
}:
let
  lib = pkgs.lib;
  fleetHosts = {
    inherit
      neumann
      orion
      pkgs
      torvalds
      turing
      ;
  };
  fleetArgs = fleetHosts // {
    inherit lib;
  };
  workstationArgs = {
    inherit
      lib
      neumann
      pkgs
      torvalds
      turing
      ;
  };
  nixFiles = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.fileFilter (file: file.hasExt "nix") ../.;
  };
in
(import ./editors.nix { inherit pkgs; })
// (import ./access.nix fleetArgs)
// (import ./t3.nix fleetArgs)
// (import ./rex.nix {
  inherit lib orion pkgs;
})
// (import ./assertions.nix {
  inherit
    lib
    orion
    pkgs
    torvalds
    ;
})
// (import ./theme.nix workstationArgs)
// (import ./luciole.nix workstationArgs)
// (import ./niri.nix workstationArgs)
// (import ./tailscale-https.nix fleetArgs)
// {
  t3-keyring-unlock = import ./t3-keyring.nix { pkgs = orion.pkgs; };
  grimoire-contract = import ./grimoire.nix (fleetArgs // { inherit grimoireHome; });
  grimoire-home = grimoireHome.activationPackage;
  nix-cache-trust = import ./nix-cache-trust.nix fleetHosts;
  inspect-contract = import ./inspect.nix { inherit pkgs torvalds; };
  package-search = import ./package-search.nix fleetArgs;
  project-shell = import ./project-shell.nix fleetArgs;
  agent-reply-policy = import ./agent-reply-policy.nix fleetArgs;
  workstation-niri-rules-contract = import ./niri-workstation.nix workstationArgs;
  zen-browser-contract = import ./zen.nix workstationArgs;
  doctor-syntax = import ./doctor.nix { inherit pkgs torvalds; };
  host-setup-contract = import ./host-setup.nix fleetHosts;
  formatting = pkgs.runCommand "nixconf-formatting" { } ''
    ${pkgs.findutils}/bin/find ${nixFiles} -type f -name '*.nix' -exec ${pkgs.nixfmt}/bin/nixfmt --check {} +
    touch "$out"
  '';
  orion = orion.config.system.build.toplevel;
  neumann = neumann.config.system.build.toplevel;
  torvalds = torvalds.config.system.build.toplevel;
  turing = turing.config.system.build.toplevel;
}
