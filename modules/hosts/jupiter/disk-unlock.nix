{
  # Opens both disks at boot with keys that only this server's TPM can release. Without
  # them, someone logs in over SSH and runs `unlock`.
  flake.modules.nixos.jupiter-disk-unlock = { config, lib, pkgs, ... }:
    let
      names = builtins.attrNames config.deployment.diskGuids;
      hostKey = "/var/lib/unlock-ssh/ssh_host_ed25519_key";
      inherit (config.systemd.network.networks) wan;

      unlock = pkgs.writeShellScript "unlock" ''
        set -u
        names="${toString names}"
        before=
        waited_seconds=0
        ask_after_seconds=20

        # One answer opens both disks, so the second question can disappear while someone types.
        # The terminal would then show the passphrase.
        stty -echo
        echo "Waiting for Jupiter's disks. This stops by itself once it starts."
        until grep -q ' /sysroot ' /proc/mounts; do
          systemd-tty-ask-password-agent --query
          sleep 1

          opened=
          for name in $names; do
            if [ -e "/dev/mapper/crypt-$name" ]; then opened="$opened $name"; fi
          done
          # During a replacement, both disks can be open while btrfs still misses the old one.
          if [ -n "$opened" ] && [ "$opened" = "$before" ] && ! btrfs device ready "/dev/mapper/crypt-''${opened##* }" 2>/dev/null; then
            waited_seconds=$((waited_seconds + 1))
          else
            waited_seconds=0
          fi
          before=$opened
          if [ $waited_seconds -lt $ask_after_seconds ]; then continue; fi
          waited_seconds=0

          if [ "$opened" = " $names" ]; then
            echo "Both disks opened, but the replacement of a disk isn't finished."
            echo "If you start anyway, run 'jupiter-disks replace' again to finish it."
          else
            echo "Only these disks opened:$opened. The data isn't complete on them."
            echo "If you start anyway, new data has no second copy until you replace the missing disk."
          fi
          stty echo
          read -rp "Type yes to start without the missing disk: " answer || exit 1
          stty -echo
          if [ "$answer" != yes ]; then continue; fi

          # Once the filesystem is mounted like this, udev counts it as complete, and the
          # normal start continues. Nothing of it is left for the next start.
          mkdir -p /run/degraded
          for name in $opened; do
            if mount -t btrfs -o degraded "/dev/mapper/crypt-$name" /run/degraded; then break; fi
          done
          for name in $opened; do udevadm trigger --action=change "/dev/mapper/crypt-$name"; done
        done
        umount /run/degraded 2>/dev/null
        echo "Jupiter is starting."
      '';
    in
    {
      boot.initrd = {
        luks.devices = lib.genAttrs (map (name: "crypt-${name}") names) (_: {
          crypttabExtraOpts = [ "nofail" "tpm2-device=auto" "tries=0" ];
        });

        network = {
          enable = true;
          ssh = {
            enable = true;
            port = 2222;
            hostKeys = [ hostKey ];
            authorizedKeys = config.users.users.matyas.openssh.authorizedKeys.keys;
          };
        };

        systemd = {
          network.networks.wan = {
            inherit (wan) matchConfig address DHCP;
            routes = builtins.filter (route: route ? Gateway) wan.routes;
          };
          extraBin = {
            inherit unlock;
            grep = lib.getExe pkgs.gnugrep;
          };
        };
      };

      system = {
        # GRUB copies this key to the unencrypted /boot, so it must never be the normal SSH host key.
        build.create-unlock-host-key = pkgs.writeShellScript "create-unlock-host-key" ''
          set -eu
          if [ ! -s ${hostKey} ]; then
            ${pkgs.coreutils}/bin/install -d -m 0700 ${dirOf hostKey}
            ${pkgs.coreutils}/bin/rm -f ${hostKey}
            ${pkgs.openssh}/bin/ssh-keygen -q -t ed25519 -N "" -C unlock -f ${hostKey}
            echo "Jupiter's SSH key for unlocking: $(${pkgs.openssh}/bin/ssh-keygen -lf ${hostKey}.pub)"
          fi
        '';
        activationScripts.unlock-host-key = "${config.system.build.create-unlock-host-key}";
      };
    };
}
