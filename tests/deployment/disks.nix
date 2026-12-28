{ deploymentHelpers, lib, ... }:
let
  inherit (deploymentHelpers) host guest check sameMembers;
  names = [ "first" "second" ];
  onBoth = test: lib.all test names;
  disk = name: host.disko.devices.disk.${name}.content.partitions;
  luks = name: host.boot.initrd.luks.devices."crypt-${name}";
  btrfsMounts = lib.filterAttrs (_: mount: mount.fsType == "btrfs") host.fileSystems;
  unlockSsh = host.boot.initrd.network.ssh;
  images = lib.concatMap (name: (guest name).microvm.volumes) (builtins.attrNames host.microvm.vms);
in
{
  flake.lib.deploymentTests.disks = {
    data-is-encrypted-on-both-disks = check "Each disk may hold only boot files and an encrypted partition."
      (onBoth (name: sameMembers (builtins.attrNames (disk name)) [ "bios" "boot" "root" ]
        && (disk name).root.content.type == "luks"
        && (disk name).boot.content.mountpoint == "/boot/${name}")
        && host.swapDevices == [ ]
        && builtins.attrNames (lib.filterAttrs (_: mount: mount.fsType != "btrfs") host.fileSystems) == [ "/boot/first" "/boot/second" ]);
    data-is-mirrored = check "Data and metadata must be on both encrypted disks."
      (let args = toString (disk "first").root.content.content.extraArgs; in
        lib.hasInfix "-d raid1" args && lib.hasInfix "-m raid1" args && lib.hasInfix "/dev/mapper/crypt-second" args);
    tpm-opens-each-disk = check "Each disk must open with the server's TPM, and no key may be on a disk."
      (host.boot.initrd.systemd.tpm2.enable && onBoth (name: (luks name).device == "/dev/disk/by-partlabel/disk-${name}-root"
        && builtins.elem "tpm2-device=auto" (luks name).crypttabExtraOpts && (luks name).keyFile == null));
    never-starts-alone-with-one-disk = check "A start with one disk must need a person, so no mount may allow it and none may give up waiting."
      (lib.all (mount: !(builtins.elem "degraded" mount.options)
        && builtins.elem "x-systemd.device-timeout=infinity" mount.options) (builtins.attrValues btrfsMounts)
        && !(lib.any (lib.hasInfix "degraded") host.boot.kernelParams));
    starts-from-either-disk = check "Each disk must have its own GRUB and boot files, and the system must start without the other's."
      (sameMembers (map (boot: boot.path) host.boot.loader.grub.mirroredBoots) (map (name: "/boot/${name}") names)
        && onBoth (name: builtins.elem "nofail" host.fileSystems."/boot/${name}".options
          && builtins.elem "umask=0077" host.fileSystems."/boot/${name}".options));
    unlock-ssh-is-separate = check "Unlocking must use the user's key, another port than normal SSH, and a host key used for nothing else."
      (host.boot.initrd.network.enable && unlockSsh.enable && !(builtins.elem unlockSsh.port host.services.openssh.ports)
        && unlockSsh.authorizedKeys == host.users.users.matyas.openssh.authorizedKeys.keys
        && !(lib.any (key: builtins.elem key.path unlockSsh.hostKeys) host.services.openssh.hostKeys));
    boot-holds-no-other-secret = check "The unencrypted boot files may hold no secret except the host key for unlocking."
      (builtins.attrNames host.boot.initrd.secrets == unlockSsh.hostKeys);
    unlock-network-matches-jupiter = check "The unlock step must use Jupiter's address, without the routes that need the VM links."
      (let initrd = host.boot.initrd.systemd.network.networks.wan; wan = host.systemd.network.networks.wan; in
        initrd.address == wan.address && initrd.matchConfig == wan.matchConfig
        && initrd.routes == [{ Gateway = "188.40.66.193"; GatewayOnLink = true; }]
        && lib.all (driver: builtins.elem driver host.boot.initrd.availableKernelModules) [ "e1000e" "igb" "igc" "r8169" ]);
    passphrase-stays-out-of-the-store = check "disko must read the passphrase from the file nixos-anywhere uploads."
      (onBoth (name: (disk name).root.content.passwordFile == "/tmp/disk-passphrase"));
    scrubs-monthly = check "A monthly scrub must repair the whole filesystem."
      (let scrub = host.services.btrfs.autoScrub; in scrub.enable && scrub.interval == "monthly" && scrub.fileSystems == [ "/" ]);
    vm-images-keep-checksums = check "VM images must be created before microvm.nix creates them without checksums."
      (images != [ ] && lib.all (name: lib.all (volume: lib.hasInfix volume.image (guest name).microvm.preStart)
        (guest name).microvm.volumes) (builtins.attrNames host.microvm.vms));
  };
}
