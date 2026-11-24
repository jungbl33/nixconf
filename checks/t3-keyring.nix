{ pkgs }:
let
  python = pkgs.python3.withPackages (packages: [ packages.pygobject3 ]);
in
pkgs.runCommand "t3-keyring-unlock" { } ''
  ${python}/bin/python3 ${./t3-keyring-unlock-test.py} \
    ${../hosts/orion/t3/unlock-keyring.py}
  ${python}/bin/python3 ${./t3-keyring-unlock-test.py} \
    ${../hosts/orion/t3/unlock-keyring.py} \
    --integration \
    ${pkgs.gnome-keyring}/bin/gnome-keyring-daemon \
    ${pkgs.dbus}/bin/dbus-run-session
  touch "$out"
''
