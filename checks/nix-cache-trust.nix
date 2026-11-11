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
# grant to whole groups or a per-command acceptance flag.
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
  && settings.accept-flake-config
) hosts;
pkgs.runCommand "nix-cache-trust-contract" { } ''
  # Capture the stock installer's invocation; never run an actual installation.
  test -x ${../install}
  ${pkgs.bash}/bin/bash -n ${../install}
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
