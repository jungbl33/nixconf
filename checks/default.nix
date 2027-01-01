{
  pkgs,
  portableDotfiles,
  guestCli,
  orion,
  neumann,
  torvalds,
  turing,
  vega,
  grimoireHjemEval,
  grimoireHjemConfigJson,
  hjemCli,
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
// (import ./aven.nix fleetArgs)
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
// (import ./mail.nix workstationArgs)
// (import ./theme.nix workstationArgs)
// (import ./luciole.nix workstationArgs)
// (import ./niri.nix workstationArgs)
// (import ./tailscale-https.nix fleetArgs)
// {
  t3-keyring-unlock = import ./t3-keyring.nix { pkgs = orion.pkgs; };
  backup-contract = import ./backup.nix {
    inherit
      lib
      orion
      pkgs
      vega
      ;
  };
  workstation-backup-contract = import ./workstation-backup.nix (
    workstationArgs // { inherit vega; }
  );
  grimoire-contract = import ./grimoire.nix (
    fleetArgs
    // {
      inherit
        grimoireHjemEval
        grimoireHjemConfigJson
        hjemCli
        ;
    }
  );
  grimoire-hjem = grimoireHjemConfigJson;
  nix-cache-trust = import ./nix-cache-trust.nix (fleetHosts // { inherit vega; });
  vega-contract = import ./vega.nix { inherit lib pkgs vega; };
  inspect-contract = import ./inspect.nix { inherit orion pkgs torvalds; };
  orion-hjem-contract = import ./hjem-orion.nix { inherit lib orion pkgs; };
  workstation-hjem-contract = import ./hjem-workstation.nix workstationArgs;
  preservation-contract = import ./preservation.nix workstationArgs;
  workstation-guest-contract = import ./guest.nix workstationArgs;
  portable-dotfiles-contract = import ./portable-dotfiles.nix {
    inherit
      guestCli
      lib
      pkgs
      portableDotfiles
      ;
  };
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
  vega = vega.config.system.build.toplevel;
}
