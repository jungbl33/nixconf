{
  lib,
  pkgs,
  torvalds,
  turing,
  neumann,
}:
let
  cfg = torvalds.config;
  disk = cfg.disko.devices.disk.torvalds;
  parts = disk.content.partitions;
  fs = cfg.fileSystems;
  initrd = cfg.boot.initrd;
  rotate = initrd.systemd.services.rotate-root;
  deviceUnit = "dev-disk-by\\x2dpartlabel-disk\\x2dtorvalds\\x2droot.device";
  state = cfg.preservation.preserveAt."/persist";
  systemPaths = map (d: d.directory) state.directories;
in
assert disk.device == "/dev/disk/by-id/nvme-KIOXIA-EXCERIA_PRO_SSD_148B4144KN26";
assert disk.content.type == "gpt";
assert cfg.hardware.enableRedistributableFirmware && cfg.hardware.cpu.amd.updateMicrocode;
assert parts.ESP.size == "1G" && parts.ESP.type == "EF00";
assert
  fs."/boot".fsType == "vfat"
  && lib.all (o: builtins.elem o fs."/boot".options) [
    "fmask=0077"
    "dmask=0077"
  ];
assert parts.swap.size == "32G" && parts.swap.content.type == "swap";
assert lib.any (s: s.device == parts.swap.content.device && s.priority == -1) cfg.swapDevices;
assert !lib.any (s: s.device == "/swap/swapfile") cfg.swapDevices;
assert cfg.zramSwap.enable && cfg.zramSwap.priority == 10;
assert parts.root.size == "100%" && parts.root.content.type == "btrfs";
assert lib.all
  (
    pair:
    let
      mount = fs.${pair.path};
    in
    mount.fsType == "btrfs"
    && mount.device == parts.root.content.device
    && parts.root.content.subvolumes.${pair.name}.mountpoint == pair.path
    && lib.all (o: builtins.elem o mount.options) [
      "subvol=${pair.name}"
      "compress=zstd"
      "noatime"
    ]
  )
  [
    {
      name = "@root";
      path = "/";
    }
    {
      name = "@home";
      path = "/home/jungblee";
    }
    {
      name = "@nix";
      path = "/nix";
    }
    {
      name = "@persist";
      path = "/persist";
    }
  ];
assert fs."/home/jungblee".neededForBoot && fs."/persist".neededForBoot && fs."/nix".neededForBoot;
assert initrd.supportedFilesystems.btrfs;
assert !rotate.unitConfig.DefaultDependencies;
assert
  builtins.elem "sysroot.mount" rotate.requiredBy && builtins.elem "sysroot.mount" rotate.before;
assert rotate.scriptArgs == lib.escapeShellArg fs."/".device;
assert builtins.elem deviceUnit rotate.requires;
assert lib.all (unit: builtins.elem unit rotate.after) [
  deviceUnit
  "local-fs-pre.target"
  "systemd-hibernate-resume.service"
];
# Direct @root reset leaves no archived roots or prune timer behind.
assert !(initrd.systemd.services ? prune-old-roots);
assert !(cfg.systemd.services ? prune-old-roots);
assert !(cfg.systemd.timers ? prune-old-roots);
assert lib.all (rule: builtins.elem rule cfg.systemd.tmpfiles.rules) [
  "d /home 0755 root root -"
  "d /persist 0755 root root -"
  "d /nix 0755 root root -"
];
assert
  cfg.preservation.enable
  && !(turing.config.preservation.enable or false)
  && !(neumann.config.preservation.enable or false);
assert
  !cfg.users.mutableUsers
  && cfg.users.users.jungblee.hashedPasswordFile == "/persist/secrets/jungblee.hash";
assert cfg.age.identityPaths == [ "/etc/age/host.key" ];
assert lib.all (path: lib.any (d: d.directory == path && d.inInitrd) state.directories) [
  "/etc/age"
  "/var/lib/nixos"
];
assert lib.any (
  f: f.file == "/etc/machine-id" && f.inInitrd && f.how == "symlink" && f.configureParent
) state.files;
assert lib.all (path: builtins.elem path systemPaths) [
  "/var/lib/hjem"
  "/etc/NetworkManager/system-connections"
  "/var/lib/tailscale"
  "/var/lib/workstation-backup-secrets"
  "/var/lib/fprint"
  "/var/log/journal"
];
# /etc/ssh must not be bind-mounted (sshd is disabled and stage-2 mounts hide
# generated ssh_config/ssh_known_hosts). /home/jungblee is durable on @home.
assert
  lib.intersectLists systemPaths [
    "/etc/ssh"
    "/var/lib/colord"
    "/var/lib/systemd/coredump"
  ] == [ ];
assert cfg.users.users.jungblee.uid == 1000;
assert builtins.elem "multi-user.target" cfg.systemd.targets.hjem.wantedBy;
assert lib.all
  (
    name:
    builtins.elem "hjem.target" cfg.systemd.services.${name}.after
    && !(builtins.elem "hjem.target" cfg.systemd.services.${name}.wants)
  )
  [
    "linger-users"
    "user@1000"
  ];
assert builtins.attrNames state.users == [ ];
assert !(cfg.hjem.users.jungblee.environment.sessionVariables ? CLAUDE_CONFIG_DIR);
pkgs.runCommand "preservation-contract" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
  rotate=${pkgs.writeText "rotate-root.sh" rotate.script}
  shellcheck "$rotate" ${./btrfs-roots-test.sh}
  bash ${./btrfs-roots-test.sh} "$rotate"
  touch "$out"
''
