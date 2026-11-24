{
  pkgs,
  orion,
  neumann,
  torvalds,
  turing,
}:
(import ./editors.nix { inherit pkgs; })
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
  inherit orion pkgs;
  lib = pkgs.lib;
})
// (import ./assertions.nix {
  inherit orion pkgs torvalds;
  lib = pkgs.lib;
})
// (import ./desktop-matrix.nix {
  inherit
    neumann
    orion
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
// {
  t3-keyring-unlock = import ./t3-keyring.nix { pkgs = orion.pkgs; };
  bootvine-contract = import ./bootvine.nix {
    inherit
      pkgs
      orion
      neumann
      torvalds
      turing
      ;
  };
  nix-cache-trust = import ./nix-cache-trust.nix {
    inherit
      pkgs
      orion
      neumann
      torvalds
      turing
      ;
  };
  inspect-contract = import ./inspect.nix { inherit pkgs; };
  package-search = import ./package-search.nix {
    inherit pkgs orion torvalds;
    lib = pkgs.lib;
  };
  project-shell = import ./project-shell.nix {
    inherit pkgs orion torvalds;
    lib = pkgs.lib;
  };
  doctor-syntax = import ./doctor.nix { inherit pkgs; };
  formatting = pkgs.runCommand "nixconf-formatting" { } ''
    while IFS= read -r -d "" file; do
      ${pkgs.nixfmt}/bin/nixfmt --check "$file"
    done < <(${pkgs.findutils}/bin/find ${../.} -type f -name '*.nix' -print0)
    touch "$out"
  '';
  orion = orion.config.system.build.toplevel;
  neumann = neumann.config.system.build.toplevel;
  torvalds = torvalds.config.system.build.toplevel;
  turing = turing.config.system.build.toplevel;
}
