{
  lib,
  modulesPath,
  ...
}:
{
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  # Verified against live GreenCloud JP KVM hardware (pc-i440fx + PIIX3,
  # Virtio network/SCSI/block/balloon, ICH9 AHCI, Intel Skylake VT-x).
  boot.initrd.availableKernelModules = [
    "ata_piix"
    "uhci_hcd"
    "virtio_pci"
    "virtio_scsi"
    "ahci"
    "sr_mod"
    "virtio_blk"
  ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ "kvm-intel" ];
  boot.extraModulePackages = [ ];

  # OS disk (/dev/vda, 60 GB) and dedicated data disk (/dev/vdb, 2 TB) are
  # addressed by filesystem label so reinstalls stay decoupled from UUID churn.
  fileSystems."/" = {
    device = "/dev/disk/by-label/vega-root";
    fsType = "ext4";
  };

  fileSystems."/srv" = {
    device = "/dev/disk/by-label/vega-data";
    fsType = "ext4";
    options = [
      "noatime"
      "nofail"
    ];
  };

  swapDevices = [ ];
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
