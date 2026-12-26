{
  flake.modules.nixos.jupiter-disks-command = { config, lib, pkgs, ... }:
    let
      inherit (config.deployment) diskGuids;
      hostKey = lib.head config.boot.initrd.network.ssh.hostKeys;

      jupiter-disks = pkgs.writeShellApplication {
        name = "jupiter-disks";
        runtimeInputs = with pkgs; [
          btrfs-progs coreutils cryptsetup dosfstools findutils gawk gnugrep gptfdisk jq openssh parted systemd util-linux
        ];
        text = ''
          umask 077
          names=(first second)
          declare -A other=([first]=second [second]=first)
          declare -A guid=(${lib.concatMapAttrsStringSep " " (name: guid: "[${name}]=${guid}") diskGuids})
          passphrase=

          fail() { echo "$1" >&2; exit 1; }

          usage() {
            cat >&2 <<EOF
          Usage: jupiter-disks <command>

            check             Check that both disks are encrypted, mirrored and open by themselves.
            replace <disk>    Set up a new disk, such as /dev/sdb, in place of the missing one.
            erase-keys        Make both disks unreadable for good, before you give the server back.
            ask-passphrase    Make the next starts ask for the passphrase.
            renew-keys        Give both disks new TPM keys, so that Jupiter starts by itself again.
          EOF
            exit 2
          }

          part() { echo "/dev/disk/by-partlabel/disk-$1-$2"; }
          disk_of() { lsblk -dnpro PKNAME "$(realpath "$1")"; }
          describe() { lsblk -dnpo NAME,MODEL,SERIAL,SIZE "$1"; }
          with_passphrase() { printf %s "$passphrase" | "$@"; }
          in_raid() { btrfs filesystem show / | grep -q "/dev/mapper/crypt-$1\$"; }
          raid_incomplete() { btrfs filesystem show / | grep -qi missing; }
          raid_complete() { in_raid first && in_raid second && ! raid_incomplete; }
          not() { ! "$@"; }

          confirm() {
            local answer
            read -rp "Type $1 to continue: " answer || true
            [ "$answer" = "$1" ] || fail "Nothing was changed."
          }

          # Reads the passphrase and tests it on the given disks.
          read_passphrase() {
            local name
            IFS= read -rsp "Disk passphrase: " passphrase || [ -n "$passphrase" ] || fail "No passphrase."
            echo
            for name in "$@"; do
              with_passphrase cryptsetup open --test-passphrase --key-slot 0 --key-file - "$(part "$name" root)" \
                || fail "This passphrase doesn't open the $name disk. Nothing was changed."
            done
          }

          both_disks_present() {
            local name
            for name in "''${names[@]}"; do
              if [ ! -e "$(part "$name" root)" ]; then fail "The $name disk is missing."; fi
            done
          }

          # Slot 0 is the passphrase.
          keep_only_passphrase() {
            local slots
            slots=$(cryptsetup luksDump --dump-json-metadata "$(part "$1" root)" | jq -r '.keyslots | keys - ["0"] | join(",")') || return
            if [ -n "$slots" ]; then systemd-cryptenroll --wipe-slot="$slots" "$(part "$1" root)"; fi
          }

          # systemd-cryptenroll takes a key of another or a cleared TPM for its own and keeps it,
          # so the old key has to go first. No PCRs, because updates of the BIOS or the boot files
          # change them, and Jupiter would then ask for the passphrase.
          renew_key() {
            if [ ! -e /dev/tpmrm0 ]; then
              echo "Jupiter has no TPM, or it is turned off. The keys of the $1 disk weren't changed." >&2
              return 1
            fi
            keep_only_passphrase "$1" && with_passphrase systemd-cryptenroll --unlock-key-file=/dev/stdin \
              --tpm2-device=auto --tpm2-pcrs= "$(part "$1" root)"
          }

          renew_keys() {
            local name
            both_disks_present
            read_passphrase "''${names[@]}"
            for name in "''${names[@]}"; do renew_key "$name"; done
            echo "Both disks have new TPM keys, and Jupiter can start by itself."
          }

          ask_passphrase() {
            local name
            both_disks_present
            # Without the keys, a wrong passphrase would lock the data for good.
            read_passphrase "''${names[@]}"
            for name in "''${names[@]}"; do keep_only_passphrase "$name"; done
            echo "The next starts wait for the passphrase. Run 'jupiter-disks renew-keys' to undo this."
          }

          erase_keys() {
            local name missing=""
            echo "This erases the keys of these disks:"
            for name in "''${names[@]}"; do
              if [ -e "$(part "$name" root)" ]; then describe "$(disk_of "$(part "$name" root)")"; else missing=$name; fi
            done
            if [ -n "$missing" ]; then echo "The $missing disk is missing and keeps its keys. If you still have it, connect it first."; fi
            echo "After the server is off, nobody can read them again, also not with the passphrase."
            confirm erase
            missing=
            for name in "''${names[@]}"; do
              if [ -e "$(part "$name" root)" ]; then cryptsetup luksErase --batch-mode "$(part "$name" root)"; else missing=$name; fi
            done
            [ -z "$missing" ] || fail "The $missing disk still has its keys, so the passphrase can still open it. The other disk's keys are gone."
            echo "The keys are gone. Jupiter runs until you turn it off, and never starts again."
          }

          refuse_unusable_disk() {
            local new=$1 target=$2 healthy_disk=$3 partition
            [ "$new" != "$healthy_disk" ] || fail "$new is the healthy disk. Nothing was changed."
            if lsblk -nro TYPE "$new" | grep -qvx -e disk -e part || [ -n "$(lsblk -nro MOUNTPOINTS "$new" | tr -d '[:space:]')" ]; then
              fail "$new is in use. Nothing was changed."
            fi
            [ "$(blockdev --getsize64 "$new")" -ge "$(blockdev --getsize64 "$healthy_disk")" ] \
              || fail "$new is smaller than the healthy disk. Nothing was changed."
            for partition in "/dev/disk/by-partlabel/disk-$target-"*; do
              if [ -e "$partition" ] && [ "$(disk_of "$partition")" != "$new" ]; then
                fail "The old $target disk is still connected as $(disk_of "$partition"). Nothing was changed."
              fi
            done
          }

          # Erases the new disk and adds it to the RAID as the target.
          set_up_disk() {
            local new=$1 target=$2 healthy_disk table=/run/partition-table
            healthy_disk=$(disk_of "$(part "''${other[$target]}" root)")

            # Left over from an interrupted run, or still waiting for the disk since the start.
            systemctl stop "boot-$target.mount"
            if [ -e "/dev/mapper/crypt-$target" ]; then cryptsetup close "crypt-$target"; fi
            refuse_unusable_disk "$new" "$target" "$healthy_disk"

            echo "This disk stays:"
            describe "$healthy_disk"
            echo "This disk will be ERASED and becomes the $target disk:"
            describe "$new"
            lsblk -no NAME,SIZE,FSTYPE,PARTLABEL "$new"
            confirm erase

            wipefs --all --quiet "$new"
            # Written in one step, because until then both disks would have the same labels.
            sgdisk --backup=$table "$healthy_disk" >/dev/null
            sgdisk --load-backup=$table --randomize-guids --move-second-header --disk-guid="''${guid[$target]}" \
              --change-name="1:disk-$target-bios" --change-name="2:disk-$target-boot" \
              --change-name="3:disk-$target-root" "$new" >/dev/null
            partprobe "$new"
            udevadm trigger --settle "$new"
            udevadm wait --settle --timeout=60 "/dev/disk/by-diskuuid/''${guid[$target]}" \
              "$(part "$target" boot)" "$(part "$target" root)"

            with_passphrase cryptsetup luksFormat --batch-mode --type luks2 --key-slot 0 --key-file - "$(part "$target" root)"
            with_passphrase cryptsetup open --key-file - "$(part "$target" root)" "crypt-$target"
            mkfs.vfat "$(part "$target" boot)" >/dev/null
            btrfs device add --force "/dev/mapper/crypt-$target" /
          }

          # The missing disk leaves the RAID last, so until everything is done it counts as
          # incomplete, and running the command again continues.
          replace() {
            local new target="" name
            new=$(realpath -e "$1") || fail "$1 doesn't exist."
            [ "$(lsblk -dnro TYPE "$new")" = disk ] || fail "$new isn't a whole disk."
            raid_incomplete || fail "No disk is missing, so there is nothing to replace."
            for name in "''${names[@]}"; do
              if ! in_raid "$name"; then target=$name; fi
            done

            if [ -n "$target" ]; then
              in_raid "''${other[$target]}" || fail "Neither disk was found in the RAID. Nothing was changed."
              read_passphrase "''${other[$target]}"
              set_up_disk "$new" "$target"
            else
              echo "Continuing the interrupted replacement. No disk will be erased."
              both_disks_present
              read_passphrase "''${names[@]}"
            fi

            echo "Adding the TPM key and renewing the SSH key for unlocking..."
            for name in "''${names[@]}"; do
              opens_with_tpm "$name" || renew_key "$name" || echo "The TPM can't be used. The data is copied anyway." >&2
              if ! mountpoint -q "/boot/$name"; then mount "/boot/$name"; fi
            done
            rm -f ${hostKey}
            ${config.system.build.create-unlock-host-key}
            NIXOS_INSTALL_BOOTLOADER=1 /nix/var/nix/profiles/system/bin/switch-to-configuration boot

            echo "Copying the data to the new disk. This can take hours. If it stops, run the command again."
            btrfs balance cancel / 2>/dev/null || true
            btrfs balance start -dconvert=raid1,soft -mconvert=raid1,soft /
            btrfs device remove missing /
            check
          }

          is_open() {
            cryptsetup isLuks "$(part "$1" root)" \
              && [ "$(cryptsetup status "crypt-$1" | awk '$1 == "device:" { print $2 }')" = "$(realpath "$(part "$1" root)")" ]
          }

          has_expected_partitions() {
            [ "$(lsblk -nro PARTLABEL "$(disk_of "$(part "$1" root)")" | grep . | sort | tr '\n' ' ')" \
              = "disk-$1-bios disk-$1-boot disk-$1-root " ]
          }

          has_only_known_keys() {
            cryptsetup luksDump --dump-json-metadata "$(part "$1" root)" | jq -e '(.keyslots | length) == 2
              and (.keyslots | keys) == (["0"] + [.tokens[] | select(.type == "systemd-tpm2").keyslots[]] | sort)' >/dev/null
          }

          opens_with_tpm() {
            # nixpkgs' cryptsetup ignores its option for the plugin folder.
            LD_LIBRARY_PATH=${config.systemd.package}/lib/cryptsetup \
              cryptsetup open --test-passphrase --token-only --token-type systemd-tpm2 "$(part "$1" root)" 2>/dev/null
          }

          has_boot_files() {
            [ "$(findmnt -nro SOURCE "/boot/$1")" = "$(realpath "$(part "$1" boot)")" ] && [ -s "/boot/$1/grub/grub.cfg" ] \
              && [ "$(realpath "/dev/disk/by-diskuuid/''${guid[$1]}")" = "$(disk_of "$(part "$1" root)")" ]
          }

          mounted_unencrypted() {
            { findmnt -rnvo SOURCE; swapon --show=NAME --noheadings; } | grep '^/dev/' | xargs realpath | sort -u \
              | grep -vx -e '/dev/zram[0-9]*' -f <(realpath --quiet /dev/mapper/crypt-{first,second} "$(part first boot)" "$(part second boot)")
          }

          key_ids() { cat "$@" | awk '{ print $2 }'; }

          check() {
            local name failed=0
            # Runs the command after the two messages, and prints the first if it succeeds.
            expect() {
              local good=$1 bad=$2
              shift 2
              if "$@"; then echo "  ok      $good"; else echo "  FAILED  $bad"; failed=1; fi
            }

            for name in "''${names[@]}"; do
              echo "$name disk"
              expect "is there" "is missing" test -e "$(part "$name" root)"
              [ -e "$(part "$name" root)" ] || continue
              expect "is encrypted and open" "isn't an open encrypted disk" is_open "$name"
              expect "has only the expected partitions" "has unexpected partitions" has_expected_partitions "$name"
              expect "opens only with the passphrase and the TPM" "has a missing or unknown key; run 'sudo jupiter-disks renew-keys'" has_only_known_keys "$name"
              expect "opens with the TPM" "doesn't open with the TPM; run 'sudo jupiter-disks renew-keys'" opens_with_tpm "$name"
              expect "has its own boot files" "has no boot files of its own" has_boot_files "$name"
            done

            echo "data"
            expect "is on both encrypted disks" "isn't on both encrypted disks" raid_complete
            expect "has two copies" "has only one copy of some of it" \
              not grep -qv -e '^GlobalReserve' -e ', RAID1: ' <<<"$(btrfs filesystem df /)"
            expect "is mounted only from encrypted disks" "is also mounted from an unencrypted place" not mounted_unencrypted
            expect "has no recorded disk errors" "has disk errors; see 'sudo btrfs device stats /'" \
              btrfs --quiet device stats --check /

            echo "unlocking"
            expect "has an SSH host key" "has no SSH host key" ssh-keygen -lf ${hostKey}.pub
            expect "has its own SSH host key" "uses the normal SSH host key" \
              not grep -qxF "$(key_ids ${hostKey}.pub)" <<<"$(key_ids /etc/ssh/ssh_host_*_key.pub)"

            if [ $failed = 1 ]; then echo "Some checks failed."; exit 1; fi
            echo "All checks passed."
          }

          [ "$(id -u)" = 0 ] || fail "Run this with sudo."
          case "''${1:-} $#" in
            "check 1") check ;;
            "replace 2") replace "$2" ;;
            "erase-keys 1") erase_keys ;;
            "ask-passphrase 1") ask_passphrase ;;
            "renew-keys 1") renew_keys ;;
            *) usage ;;
          esac
        '';
      };
    in
    {
      environment.systemPackages = [ jupiter-disks ];
      # The installer runs it too, to write the first keys.
      system.build = { inherit jupiter-disks; };
    };
}
