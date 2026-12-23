{
  flake.modules.nixos.microvm-guest = { config, lib, pkgs, ... }: {
    options.deployment.microvm = {
      interfaceName = lib.mkOption {
        type = lib.types.str;
        description = "Name assigned to the guest virtio network interface.";
      };
      address = lib.mkOption {
        type = lib.types.str;
        description = "IPv4 address the host routes to this VM.";
      };
      gateway = lib.mkOption {
        type = lib.types.str;
        description = "The host's IPv4 address on this VM's link.";
      };
      connectsTo = lib.mkOption {
        type = lib.types.attrsOf (lib.types.listOf lib.types.port);
        default = { };
        description = "TCP ports this VM uses on other VMs, by VM name. The host forwards nothing else between VMs.";
      };
    };

    config = {
      microvm = {
        # microvm.nix creates images without btrfs checksums, but only those that don't exist yet.
        preStart = lib.concatMapStrings ({ image, size, fsType, ... }: ''
          if [ ! -e '${image}' ]; then
            ${pkgs.coreutils}/bin/truncate -s ${toString size}M '${image}.new'
            ${pkgs.e2fsprogs}/bin/mkfs.${fsType} -q -F '${image}.new'
            ${pkgs.coreutils}/bin/mv '${image}.new' '${image}'
          fi
        '') config.microvm.volumes;
        volumes = [
          {
            image = "ssh-host-keys.img";
            mountPoint = "/var/lib/ssh";
            size = 32;
          }
        ];
        shares = [
          {
            source = "/nix/store";
            mountPoint = "/nix/.ro-store";
            tag = "ro-store";
            proto = "virtiofs";
          }
        ];
      };

      networking.useDHCP = false;

      services.openssh.hostKeys = lib.mkIf config.services.openssh.enable (lib.mkDefault [
        {
          type = "rsa";
          bits = 4096;
          path = "/var/lib/ssh/ssh_host_rsa_key";
        }
        {
          type = "ed25519";
          path = "/var/lib/ssh/ssh_host_ed25519_key";
        }
      ]);
      systemd.services = lib.mkIf config.services.openssh.enable {
        sshd.unitConfig.RequiresMountsFor = [ "/var/lib/ssh" ];
        sshd-keygen = lib.mkIf config.services.openssh.generateHostKeys {
          unitConfig.RequiresMountsFor = [ "/var/lib/ssh" ];
        };
      };

      systemd.network = {
        enable = true;
        links."10-lan" = {
          matchConfig.Driver = "virtio_net";
          linkConfig = {
            NamePolicy = "";
            Name = config.deployment.microvm.interfaceName;
          };
        };

        networks.lan = {
          matchConfig = {
            Type = "ether";
            Name = config.deployment.microvm.interfaceName;
          };

          address = [ "${config.deployment.microvm.address}/32" ];
          routes = [{ Gateway = config.deployment.microvm.gateway; GatewayOnLink = true; }];
        };
      };
    };
  };
}
