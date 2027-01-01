let
  subvolume = mountpoint: {
    inherit mountpoint;
    mountOptions = [
      "compress=zstd"
      "noatime"
    ];
  };
in
{
  disko.devices.disk.torvalds = {
    type = "disk";
    device = "/dev/disk/by-id/nvme-KIOXIA-EXCERIA_PRO_SSD_148B4144KN26";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          priority = 1;
          size = "1G";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [
              "fmask=0077"
              "dmask=0077"
            ];
          };
        };
        swap = {
          priority = 2;
          size = "32G";
          type = "8200";
          content = {
            type = "swap";
            priority = -1;
          };
        };
        root = {
          size = "100%";
          content = {
            type = "btrfs";
            subvolumes = {
              "@root" = subvolume "/";
              "@home" = subvolume "/home/jungblee";
              "@nix" = subvolume "/nix";
              "@persist" = subvolume "/persist";
            };
          };
        };
      };
    };
  };

  fileSystems."/home/jungblee".neededForBoot = true;
  fileSystems."/persist".neededForBoot = true;
  fileSystems."/nix".neededForBoot = true;
  boot.initrd.supportedFilesystems = [ "btrfs" ];
}
