{
  pkgs,
  orion,
  neumann,
  torvalds,
  turing,
}:
(import ./editors.nix { inherit pkgs; })
// (import ./aven.nix {
  inherit
    neumann
    orion
    pkgs
    torvalds
    turing
    ;
  lib = pkgs.lib;
})
// (import ./access.nix {
  inherit
    neumann
    orion
    pkgs
    torvalds
    turing
    ;
  lib = pkgs.lib;
})
// (import ./secondbrain.nix {
  inherit orion pkgs;
  lib = pkgs.lib;
})
// (import ./t3.nix {
  inherit
    neumann
    orion
    pkgs
    torvalds
    turing
    ;
  lib = pkgs.lib;
})
// (import ./rex.nix {
  inherit orion pkgs;
  lib = pkgs.lib;
})
// (import ./assertions.nix {
  inherit orion pkgs torvalds;
  lib = pkgs.lib;
})
// (import ./mail.nix {
  inherit
    neumann
    pkgs
    torvalds
    turing
    ;
  lib = pkgs.lib;
})
// (import ./theme.nix {
  inherit
    neumann
    pkgs
    torvalds
    turing
    ;
  lib = pkgs.lib;
})
// (import ./luciole.nix {
  inherit
    neumann
    pkgs
    torvalds
    turing
    ;
  lib = pkgs.lib;
})
// (import ./niri.nix {
  inherit
    neumann
    pkgs
    torvalds
    turing
    ;
  lib = pkgs.lib;
})
// (import ./tailscale-https.nix {
  inherit
    neumann
    orion
    pkgs
    torvalds
    turing
    ;
  lib = pkgs.lib;
})
// {
  t3-keyring-unlock = import ./t3-keyring.nix { pkgs = orion.pkgs; };
  nix-cache-trust = import ./nix-cache-trust.nix {
    inherit
      pkgs
      orion
      neumann
      torvalds
      turing
      ;
  };
  inspect-contract = import ./inspect.nix { inherit pkgs torvalds; };
  package-search = import ./package-search.nix {
    inherit
      neumann
      orion
      pkgs
      torvalds
      turing
      ;
    lib = pkgs.lib;
  };
  project-shell = import ./project-shell.nix {
    inherit
      neumann
      orion
      pkgs
      torvalds
      turing
      ;
    lib = pkgs.lib;
  };
  agent-reply-policy = import ./agent-reply-policy.nix {
    inherit
      neumann
      orion
      pkgs
      torvalds
      turing
      ;
    lib = pkgs.lib;
  };
  workstation-niri-rules-contract = import ./niri-workstation.nix {
    inherit
      neumann
      pkgs
      torvalds
      turing
      ;
    lib = pkgs.lib;
  };
  zen-browser-contract = import ./zen.nix {
    inherit
      neumann
      pkgs
      torvalds
      turing
      ;
    lib = pkgs.lib;
  };
  doctor-syntax = import ./doctor.nix { inherit pkgs torvalds; };
  host-setup-contract = import ./host-setup.nix {
    inherit
      pkgs
      orion
      neumann
      torvalds
      turing
      ;
  };
  formatting = pkgs.runCommand "nixconf-formatting" { } ''
    ${pkgs.findutils}/bin/find ${../.} -type f -name '*.nix' -exec ${pkgs.nixfmt}/bin/nixfmt --check {} +
    touch "$out"
  '';
  orion = orion.config.system.build.toplevel;
  neumann = neumann.config.system.build.toplevel;
  torvalds = torvalds.config.system.build.toplevel;
  turing = turing.config.system.build.toplevel;
}
