{ inputs, ... }:
let
  devices = {
    first = "/dev/disk/by-id/ata-ST4000NM0024-1HT178_Z4F0EAL2";
    second = "/dev/disk/by-id/ata-ST4000NM0024-1HT178_S4F00BRX";
  };
  # nixos-anywhere uploads it here, into the installer's memory.
  passphraseFile = "/tmp/disk-passphrase";

  mountpoints = {
    "@" = "/";
    "@nix" = "/nix";
    "@home" = "/home";
    "@log" = "/var/log";
    "@microvms" = "/var/lib/microvms";
  };
  subvolume = mountpoint: {
    inherit mountpoint;
    # Only a person may start Jupiter without a disk, so a missing one is waited for.
    mountOptions = [ "compress=zstd:6" "x-systemd.device-timeout=infinity" ];
  };
in
{
  flake.modules.nixos.jupiter-disko = { config, lib, ... }:
    let
      inherit (config.deployment) diskGuids;
      jupiterDisks = lib.getExe config.system.build.jupiter-disks;

      disk = name: content: {
        type = "disk";
        device = devices.${name};
        content = {
          type = "gpt";
          preCreateHook = ''
            if ! blkid "${devices.${name}}" >&2; then
              sgdisk --clear --disk-guid=${diskGuids.${name}} "${devices.${name}}"
            fi
          '';
          partitions = {
            bios = { priority = 1; size = "1M"; type = "EF02"; };
            boot = {
              priority = 2;
              size = "2G";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot/${name}";
                mountOptions = [ "umask=0077" "nofail" ];
              };
            };
            root = {
              size = "100%";
              content = {
                type = "luks";
                name = "crypt-${name}";
                passwordFile = passphraseFile;
                inherit content;
              };
            };
          };
        };
      };
    in
    {
      imports = [ inputs.disko.nixosModules.disko ];

      options.deployment.diskGuids = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        readOnly = true;
        default = {
          first = "3c0b7f0e-6a53-4d0c-9a53-6f1f5f0c7a01";
          second = "3c0b7f0e-6a53-4d0c-9a53-6f1f5f0c7a02";
        };
        description = "Partition table IDs. A replacement disk gets the ID of the disk it replaces, so GRUB still finds it.";
      };

      config = {
        disko.devices = {
          _meta.deviceDependencies.disk.first = [ [ "disk" "second" ] ];

          disk = {
            first = disk "first" {
              type = "btrfs";
              extraArgs = [ "-L" "jupiter-root" "-d" "raid1" "-m" "raid1" "/dev/mapper/crypt-second" ];
              subvolumes = lib.mapAttrs (_: subvolume) mountpoints;
            } // {
              # The installer has no udev rule for the disk IDs, and GRUB is installed from there.
              # Without a TPM in the installer, the first start asks for the passphrase.
              postCreateHook = ''
                mkdir -p /dev/disk/by-diskuuid
                ${lib.concatMapAttrsStringSep "\n" (name: guid:
                  ''ln -sfn "$(realpath "${devices.${name}}")" /dev/disk/by-diskuuid/${guid}'') diskGuids}
                ${jupiterDisks} renew-keys < ${passphraseFile} || echo "The disks have no TPM key. Run 'jupiter-disks renew-keys' after the install." >&2
              '';
            };
            second = disk "second" null;
          };
        };

        fileSystems = lib.genAttrs (lib.attrValues mountpoints) (_: {
          device = lib.mkForce "/dev/disk/by-label/jupiter-root";
        });

        zramSwap = {
          enable = true;
          memoryPercent = 25;
        };

        services = {
          btrfs.autoScrub.enable = true;
          udev.extraRules = ''
            SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ENV{ID_PART_TABLE_UUID}=="?*", SYMLINK+="disk/by-diskuuid/$env{ID_PART_TABLE_UUID}"
          '';
        };

        boot.loader.grub = {
          enable = true;
          efiSupport = false;
          configurationLimit = 15;
          copyKernels = true;
          # disko adds each disk by its hardware ID, which changes with the disk.
          devices = lib.mkForce [ ];
          mirroredBoots = lib.mapAttrsToList (name: guid: {
            path = "/boot/${name}";
            devices = [ "/dev/disk/by-diskuuid/${guid}" ];
          }) diskGuids;
        };
      };
    };
}
