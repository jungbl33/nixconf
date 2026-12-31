{
  orion,
  pkgs,
  torvalds,
}:
let
  home = {
    config = {
      programs.helix.enable = true;
      home.packages = [
        {
          name = "home-pkg-1";
          version = "1";
          outPath = "/nix/store/home-pkg";
        }
      ];
    };
    options.programs.helix.enable.definitionsWithLocations = [
      {
        file = "actual-user.nix";
        value = true;
      }
    ];
  };
  emptyHomeHost = {
    config.networking.hostName = "empty-home";
    options.home-manager.users.valueMeta.attrs.jungblee.configuration = {
      config.home.packages = [ ];
      options = { };
    };
  };
  configuration = {
    config = {
      networking.hostName = "fixture";
      system.build.toplevel = throw "Inspection must not force a system build";
      environment.systemPackages = [
        {
          name = "same.name-1";
          version = "1";
          outPath = "/nix/store/first";
        }
        {
          name = "other";
          outPath = "/nix/store/other";
        }
        {
          name = "same.name-1";
          version = "1";
          outPath = "/nix/store/second";
        }
        {
          name = "same.name-1";
          version = "1";
          outPath = "/nix/store/first";
        }
        "/opt/string-package"
        /path-package
        {
          name = "lazy";
          outPath = throw "Listing names must not force package paths";
        }
      ];
    };
    options = {
      networking.hostName.definitionsWithLocations = [
        {
          file = "actual-system.nix";
          value = "fixture";
        }
      ];
      home-manager.users = {
        valueMeta.attrs.jungblee.configuration = home;
        type.getSubOptions = throw "Schema is not the evaluated user's definitions";
      };
    };
  };
  view = import ../inspect.nix {
    configurations = {
      test = configuration;
      empty-home = emptyHomeHost;
      unselected = throw "Listing hosts must not evaluate them";
      system-only = {
        config.networking.hostName = "system-only";
        options = throw "System browsing must not require Home metadata";
      };
    };
  };
  packages = view.hosts.test.packages.system;
  realView = import ../inspect.nix {
    configurations = {
      inherit orion torvalds;
    };
  };
in
assert realView.hosts.torvalds.system.networking.hostName == "torvalds";
assert realView.hosts.torvalds.home.enable;
assert realView.hosts.torvalds.home.programs.noctalia.enable;
assert realView.hosts.orion.system.networking.hostName == "orion";
assert realView.hosts.orion.home.enable;
assert realView.hosts.orion.packages.home != { };
assert
  builtins.isList realView.hosts.torvalds.options.home.programs.noctalia.enable.definitionsWithLocations
  && realView.hosts.torvalds.options.home.programs.noctalia.enable.definitionsWithLocations != [ ];
assert
  builtins.attrNames view.hosts == [
    "empty-home"
    "system-only"
    "test"
    "unselected"
  ];
assert builtins.all (name: builtins.hasAttr name view.hosts.unselected) [
  "home"
  "options"
  "packages"
  "system"
];
assert view.hosts.system-only.system.networking.hostName == "system-only";
assert view.nixosConfigurations.test.config.networking.hostName == "fixture";
assert view.hosts.test.home.programs.helix.enable;
assert
  view.hosts.test.options.home.programs.helix.enable.definitionsWithLocations
  == home.options.programs.helix.enable.definitionsWithLocations;
assert
  (builtins.head view.hosts.test.options.system.networking.hostName.definitionsWithLocations).file
  == "actual-system.nix";
assert
  builtins.attrNames packages == [
    "lazy"
    "other"
    "path-package"
    "same.name-1"
    "string-package"
  ];
assert
  map (package: package.index) packages."same.name-1" == [
    0
    2
    3
  ];
assert
  map (package: package.path) packages."same.name-1" == [
    "/nix/store/first"
    "/nix/store/second"
    "/nix/store/first"
  ];
assert (builtins.head packages.other).version == null;
assert (builtins.head packages."string-package").path == "/opt/string-package";
assert (builtins.head packages."path-package").path == "/path-package";
assert (builtins.head packages.lazy).name == "lazy";
assert builtins.attrNames view.hosts.test.packages.home == [ "home-pkg-1" ];
assert (builtins.head view.hosts.test.packages.home."home-pkg-1").path == "/nix/store/home-pkg";
assert view.hosts.empty-home.packages.home == { };
pkgs.runCommand "inspect-contract" { } ''
  touch "$out"
''
