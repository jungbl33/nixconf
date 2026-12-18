{
  pkgs,
  orion,
  neumann,
  torvalds,
  turing,
  vega,
}:
let
  inherit (pkgs) lib;
  hosts = [
    orion
    neumann
    torvalds
    turing
    vega
  ];
  flakeNixConfig = (import ../flake.nix).nixConfig;
  sortedUnique = xs: lib.sort builtins.lessThan (lib.unique xs);
  fleetSubstituters = sortedUnique (
    lib.concatMap (host: host.config.nix.settings.extra-substituters or [ ]) hosts
  );
  fleetPublicKeys = sortedUnique (
    lib.concatMap (host: host.config.nix.settings.extra-trusted-public-keys or [ ]) hosts
  );
  workstations = [
    neumann
    torvalds
    turing
  ];
  numtideCache = "https://cache.numtide.com";
  numtideKey = "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=";
  noctaliaCache = "https://noctalia.cachix.org";
  noctaliaKey = "noctalia.cachix.org-1:pCOR47nnMEo5thcxNDtzWpOxNFQsBRglJzxWPp3dkU4=";
  vegaCache = "http://vega:8080/nixconf";
  vegaKey = "nixconf:QZRVz1HIm8dzeD/vKaA60Y6aQJDy+M+8Md+yeY8f0kI=";
  trustsCache =
    cache: key: host:
    builtins.elem cache (host.config.nix.settings.extra-substituters or [ ])
    && builtins.elem key (host.config.nix.settings.extra-trusted-public-keys or [ ]);
in
# Cache hints must reach the daemon on the operator's first build, with no
# grant to whole groups or a per-command acceptance flag, and flake.nix hints
# must stay aligned with the evaluated fleet daemon defaults.
assert builtins.all (
  host:
  let
    settings = host.config.nix.settings;
  in
  builtins.sort builtins.lessThan settings.trusted-users == [
    "jungblee"
    "root"
  ]
) hosts;
assert builtins.all (trustsCache numtideCache numtideKey) hosts;
assert builtins.all (trustsCache vegaCache vegaKey) hosts;
assert builtins.all (trustsCache noctaliaCache noctaliaKey) workstations;
assert sortedUnique flakeNixConfig.extra-substituters == fleetSubstituters;
assert sortedUnique flakeNixConfig.extra-trusted-public-keys == fleetPublicKeys;
pkgs.runCommand "nix-cache-trust-contract" { } ''
  # Capture the stock installer's invocation; never run an actual installation.
  test -x ${../install}
  mkdir -p bin checkout
  cp ${../install} checkout/install
  export NIXCONF_INSTALL_TEST_LOG="$PWD/install-arguments"
  cat > bin/nixos-install <<'EOF'
  #!${pkgs.runtimeShell}
  printf '%s\n' "$PWD" "$@" > "$NIXCONF_INSTALL_TEST_LOG"
  EOF
  chmod +x bin/nixos-install
  export PATH="$PWD/bin:$PATH"
  ${pkgs.bash}/bin/bash checkout/install torvalds --root "/mnt/new root" --no-root-passwd
  cat > expected <<EOF
  $PWD/checkout
  --option
  accept-flake-config
  true
  --flake
  .#torvalds
  --root
  /mnt/new root
  --no-root-passwd
  EOF
  ${pkgs.diffutils}/bin/diff -u expected "$NIXCONF_INSTALL_TEST_LOG"
  rm "$NIXCONF_INSTALL_TEST_LOG"
  ${pkgs.bash}/bin/bash checkout/install --help >/dev/null
  if ${pkgs.bash}/bin/bash checkout/install >/dev/null 2>&1; then
    echo "installer accepted a missing host" >&2
    exit 1
  fi
  test ! -e "$NIXCONF_INSTALL_TEST_LOG"
  touch "$out"
''
