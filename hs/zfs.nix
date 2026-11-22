# ZFS for external/data disks only. Root stays on ext4, so ZFS is not
# added to the initrd (boot.initrd.supportedFilesystems is left alone).
{ config, lib, pkgs, ... }:

let
  # Newest kernel that the current ZFS module still supports.
  zfsCompatibleKernelPackages = lib.filterAttrs (
    name: kernelPackages:
    (builtins.match "linux_[0-9]+_[0-9]+" name) != null
    && (builtins.tryEval kernelPackages).success
    && (!kernelPackages.${config.boot.zfs.package.kernelModuleAttribute}.meta.broken)
  ) pkgs.linuxKernel.packages;
  latestKernelPackage = lib.last (
    lib.sort (a: b: (lib.versionOlder a.kernel.version b.kernel.version)) (
      builtins.attrValues zfsCompatibleKernelPackages
    )
  );
in
{
  boot.kernelPackages = latestKernelPackage;
  boot.supportedFilesystems.zfs = true;

  # Required by ZFS; must be unique per machine and stay stable.
  networking.hostId = "3a057a7a";

  # Root isn't on ZFS, so never force-import pools at boot.
  boot.zfs.forceImportRoot = false;

  # Pools on external disks to import automatically at boot, e.g. [ "tank" ].
  # Leave empty to import manually with `zpool import <pool>`.
  boot.zfs.extraPools = [ "tank" ];

  services.zfs.autoScrub.enable = true;
  services.zfs.trim.enable = true;
}
