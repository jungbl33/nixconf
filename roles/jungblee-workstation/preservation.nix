{
  config,
  lib,
  utils,
  ...
}:
let
  dev = config.fileSystems."/".device;
  deviceUnit = "${utils.escapeSystemdPath dev}.device";
  private = directory: {
    inherit directory;
    mode = "0700";
  };
  # Order linger/user-manager startup after the boot-time hjem.target job without
  # Wants=hjem.target: hjem-activate@ is Type=oneshot without RemainAfterExit, so
  # a second transaction pulling hjem.target while hjem-reload@ is running can
  # retrigger hjem-activate@ before hjem-update-state@ writes the new manifest.
  afterHjem = {
    after = [ "hjem.target" ];
  };
in
{
  boot.initrd.systemd = {
    services.rotate-root = {
      description = "Reset the ephemeral Btrfs root subvolume before mounting sysroot";
      unitConfig.DefaultDependencies = false;
      requiredBy = [ "sysroot.mount" ];
      before = [ "sysroot.mount" ];
      requires = [ deviceUnit ];
      after = [
        deviceUnit
        "local-fs-pre.target"
        "systemd-hibernate-resume.service"
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      scriptArgs = lib.escapeShellArg dev;
      script = builtins.readFile ./rotate-root.sh;
    };
  };

  users.mutableUsers = false;
  users.users.jungblee = {
    uid = 1000;
    hashedPasswordFile = "/persist/secrets/jungblee.hash";
  };

  # logind can start the manager from an existing linger file before
  # linger-users reconciles the declared accounts.
  systemd.services.linger-users = lib.mkIf config.users.manageLingering afterHjem;
  systemd.services."user@1000" = afterHjem // {
    overrideStrategy = "asDropin";
  };

  # Every user must be able to traverse the mount roots, whatever umask the
  # installer used to create them.
  systemd.tmpfiles.rules = [
    "d /home 0755 root root -"
    "d /persist 0755 root root -"
    "d /nix 0755 root root -"
  ];

  # Only system state belongs in /persist: /home/jungblee lives on its own
  # durable @home Btrfs subvolume, while /home/guest stays on ephemeral @root.
  preservation.enable = true;
  preservation.preserveAt."/persist" = {
    files = [
      {
        file = "/etc/machine-id";
        how = "symlink";
        inInitrd = true;
        configureParent = true;
      }
    ];
    directories = [
      {
        directory = "/var/lib/nixos";
        inInitrd = true;
      }
      {
        directory = "/etc/age";
        mode = "0700";
        inInitrd = true;
      }
      "/var/lib/hjem"
      (private "/etc/NetworkManager/system-connections")
      "/var/lib/NetworkManager"
      (private "/var/lib/tailscale")
      (private "/etc/tailscale-https")
      (private "/var/lib/workstation-backup-secrets")
      (private "/var/lib/bluetooth")
      (private "/var/lib/fprint")
      {
        directory = "/var/lib/acme";
        user = "acme";
        group = "acme";
        mode = "0755";
      }
      {
        directory = "/var/lib/caddy";
        user = "caddy";
        group = "caddy";
        mode = "0750";
      }
      "/var/lib/upower"
      "/var/lib/fwupd"
      "/var/lib/AccountsService"
      "/var/lib/systemd/backlight"
      "/var/lib/systemd/rfkill"
      "/var/lib/systemd/timers"
      {
        directory = "/var/lib/systemd/timesync";
        user = "systemd-timesync";
        group = "systemd-timesync";
      }
      "/var/lib/systemd/linger"
      {
        directory = "/var/log/journal";
        group = "systemd-journal";
        mode = "2755";
      }
    ];
  };
}
