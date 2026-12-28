{ config, inputs, lib, ... }:
let
  jupiter = config.flake.nixosConfigurations.jupiter.config;
  inherit (config.flake.modules) nixos;
  inherit (jupiter.disko.devices) disk;
  # Test keys, used nowhere else.
  sshKey = "${inputs.nixpkgs}/nixos/tests/initrd-network-ssh/id_ed25519";

  # Jupiter's real disk, unlock and network modules, without its services.
  server = { lib, modulesPath, ... }: {
    imports = [
      nixos.jupiter-disko nixos.jupiter-disk-unlock nixos.jupiter-disks-command nixos.jupiter-network
      "${modulesPath}/testing/test-instrumentation.nix"
      "${modulesPath}/profiles/qemu-guest.nix"
    ];
    networking = { hostName = "jupiter"; useNetworkd = true; useDHCP = false; };
    users.users.matyas = {
      isNormalUser = true;
      openssh.authorizedKeys.keys = [ (lib.fileContents "${sshKey}.pub") ];
    };
    services.openssh.enable = true;
    boot = {
      initrd.availableKernelModules = [ "ahci" "sd_mod" "9p" "9pnet_virtio" ];
      loader.timeout = lib.mkForce 1;
    };
    # The store comes from the test's host, because copying it takes too long without KVM.
    fileSystems."/nix/store" = {
      device = "nix-store";
      fsType = "9p";
      neededForBoot = true;
      options = [ "trans=virtio" "version=9p2000.L" "cache=loose" "msize=131072" ];
    };
    documentation.enable = false;
    system.stateVersion = "26.05";
  };
in
{
  perSystem = { pkgs, system, ... }: {
    checks = lib.optionalAttrs (system == jupiter.nixpkgs.hostPlatform.system) {
      runtime-jupiter-disks = pkgs.testers.runNixOSTest ({ config, hostPkgs, ... }:
        let
          evaluate = modules: (inputs.nixpkgs.lib.nixosSystem { modules = [ { nixpkgs.pkgs = pkgs; } server ] ++ modules; }).config;
          installed = evaluate [ ];
          toplevel = installed.system.build.toplevel;
          # A later version of the configuration, which still names the old disk.
          updated = (evaluate [{ environment.etc.updated.text = "yes"; }]).system.build.toplevel;
          unlockPort = toString installed.boot.initrd.network.ssh.port;
          address = lib.removeSuffix "/32" (lib.head jupiter.systemd.network.networks.wan.address);
          gateway = (lib.head (builtins.filter (route: route ? Gateway) jupiter.systemd.network.networks.wan.routes)).Gateway;
          qemu = (import "${inputs.nixpkgs}/nixos/lib/qemu-common.nix" { inherit lib; inherit (pkgs) stdenv; }).qemuBinary config.qemu.package;
        in
        {
          name = "jupiter-disks";

          nodes = {
            installer = { pkgs, ... }: {
              virtualisation = {
                memorySize = 2048;
                qemu.options = [ "-device ahci,id=sata" ];
              };
              boot.supportedFilesystems = [ "btrfs" "vfat" ];
              environment.systemPackages = [ pkgs.nixos-install-tools ];
              system.extraDependencies = [ installed.system.build.diskoScript toplevel updated ];
              documentation.enable = false;
            };
            # Stands in for the router and for the user's Mac.
            client = { pkgs, ... }: {
              networking = {
                useDHCP = false;
                interfaces.eth1.ipv4 = {
                  addresses = lib.mkForce [{ address = gateway; prefixLength = 32; }];
                  routes = [{ inherit address; prefixLength = 32; }];
                };
              };
              environment = {
                systemPackages = [ pkgs.expect ];
                etc.sshKey = { source = sshKey; mode = "0600"; };
              };
              documentation.enable = false;
            };
          };

          testScript = ''
            import os
            import subprocess
            import time

            passphrase = "correct horse battery"
            qemu_img = "${config.qemu.package}/bin/qemu-img"
            images = {}

            def new_disk(name, size="12G"):
                path = f"{os.environ.get('TMPDIR', '/tmp')}/{name}.qcow2"
                subprocess.run([qemu_img, "create", "-f", "qcow2", path, size], check=True)
                images[name] = path

            def disk_flags(disks, bootable=True):
                flags = []
                for port, (image, serial) in enumerate(disks):
                    flags += [
                        f"-drive file={images[image]},id={image},if=none,format=qcow2,cache=unsafe",
                        f"-device ide-hd,bus=sata.{port},drive={image},model=ST4000NM0024-1HT178,serial={serial}"
                        + (f",bootindex={port}" if bootable else ""),
                    ]
                return flags

            def tpm_flags(tpm):
                """Starts this virtual TPM, which keeps its keys between starts, and returns its QEMU flags."""
                if tpm is None:
                    return []
                state = f"{os.environ.get('TMPDIR', '/tmp')}/tpm-{tpm}"
                os.makedirs(state, exist_ok=True)
                if os.path.exists(f"{state}/socket"):
                    os.remove(f"{state}/socket")
                subprocess.Popen([
                    "${hostPkgs.swtpm}/bin/swtpm", "socket", "--tpm2", "--terminate",
                    "--tpmstate", f"dir={state}", "--ctrl", f"type=unixio,path={state}/socket",
                ])
                while not os.path.exists(f"{state}/socket"):
                    time.sleep(0.1)
                return [f"-chardev socket,id=tpm,path={state}/socket", "-tpmdev emulator,id=tpm,chardev=tpm", "-device tpm-tis,tpmdev=tpm"]

            FIRST = ("first", "${lib.last (lib.splitString "_" disk.first.device)}")
            SECOND = ("second", "${lib.last (lib.splitString "_" disk.second.device)}")
            SPARE = ("spare", "NEWDISK1")
            boots = 0
            ssh = "ssh -i /etc/sshKey -p ${unlockPort} -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@${address}"

            def boot(disks, network=True, tpm="other", card="e1000e,mac=90:1b:0e:fc:ee:3d"):
                """Starts Jupiter from these disks, like the BIOS does."""
                global boots
                boots += 1
                nic = "vde,id=wan,sock=$QEMU_VDE_SOCKET_1" if network else "user,id=wan,restrict=on"
                machine = create_machine(" ".join([
                    "${qemu} -m 2048 -smp 2",
                    "-virtfs local,path=/nix/store,security_model=none,mount_tag=nix-store",
                    f"-netdev {nic} -device {card},netdev=wan",
                    "-device ahci,id=sata",
                    *disk_flags(disks),
                    *tpm_flags(tpm),
                ]), name=f"jupiter{boots}")
                # Without this, the driver leaves it running at the end and never exits.
                driver.machines_qemu.append(machine)
                machine.start()
                return machine

            def stop(machine):
                machine.succeed("sync")
                machine.shutdown()

            def unlock_answers(steps):
                """Runs unlock over SSH and answers its questions."""
                client.wait_until_succeeds("nc -z -w 2 ${address} ${unlockPort}", timeout=900)
                client.succeed(
                    f"cat > /tmp/unlock.exp <<'EOF'\n"
                    "set timeout 900\n"
                    "spawn ssh -tt -i /etc/sshKey -p ${unlockPort} -o StrictHostKeyChecking=accept-new"
                    " -o UserKnownHostsFile=/tmp/known_hosts root@${address} unlock\n"
                    f"{steps}\nEOF"
                )
                return client.succeed("expect /tmp/unlock.exp 2>&1", timeout=1800)

            TYPE_PASSPHRASE = f"""
              -re "assphrase.*:" {{ sleep 1; send "{passphrase}\\r"; exp_continue }}
            """

            UNLOCK_BOTH = "expect {" + TYPE_PASSPHRASE + "\"Type yes\" { exit 3 }\n eof {}\n timeout { exit 2 }\n}"

            def wait_until_running(machine):
                machine.wait_for_unit("multi-user.target", timeout=1800)

            def start_with_one_disk(machine):
                output = unlock_answers("expect {\n assphrase { exit 3 }\n \"Type yes\" { send \"yes\\r\"; exp_continue }\n eof {}\n timeout { exit 2 }\n}")
                assert "Type yes" in output, output
                wait_until_running(machine)
                machine.fail("mountpoint /run/degraded")

            def fails_with(machine, command, message):
                status, output = machine.execute(f"{command} 2>&1", timeout=900)
                assert status != 0 and message in output, output

            for name in ["first", "second"]:
                new_disk(name)
            new_disk("spare", "13G")
            new_disk("small", "6G")

            with subtest("installing needs only the passphrase file"):
                os.environ["QEMU_OPTS"] = " ".join(disk_flags([FIRST, SECOND], bootable=False) + tpm_flags("jupiter"))
                installer.start()
                del os.environ["QEMU_OPTS"]
                installer.wait_for_unit("multi-user.target", timeout=1800)
                # With a newline, as `op read` writes it.
                installer.succeed(f"echo '{passphrase}' > /tmp/disk-passphrase")
                disko_output = installer.succeed("${installed.system.build.diskoScript} 2>&1", timeout=1800)
                assert passphrase not in disko_output, "disko printed the passphrase"
                installer.succeed("echo private-data > /mnt/home/private")
                installer.succeed(
                    "mkdir -p /mnt/nix/store /mnt/etc /mnt/nix/var/nix/profiles",
                    "mount --bind /nix/store /mnt/nix/store",
                    "touch /mnt/etc/NIXOS",
                    "nix-env -p /mnt/nix/var/nix/profiles/system --set ${toplevel}",
                )
                install_output = installer.succeed("NIXOS_INSTALL_BOOTLOADER=1 nixos-enter --root /mnt -- ${toplevel}/bin/switch-to-configuration boot 2>&1", timeout=1800)
                fingerprint = installer.succeed("ssh-keygen -lf /mnt/var/lib/unlock-ssh/ssh_host_ed25519_key.pub").split()[1]
                assert fingerprint in install_output, install_output
                installer.succeed("umount /mnt/nix/store")
                stop(installer)

            with subtest("starts by itself with both disks and no network"):
                machine = boot([FIRST, SECOND], network=False, tpm="jupiter")
                wait_until_running(machine)
                print(machine.succeed("jupiter-disks check"))
                assert machine.succeed("cat /home/private") == "private-data\n"

            with subtest("check notices a weakened disk"):
                machine.succeed("cp /etc/ssh/ssh_host_ed25519_key.pub /tmp/pub && cp /var/lib/unlock-ssh/ssh_host_ed25519_key.pub /etc/ssh/ssh_host_ed25519_key.pub")
                fails_with(machine, "jupiter-disks check", "uses the normal SSH host key")
                machine.succeed("cp /tmp/pub /etc/ssh/ssh_host_ed25519_key.pub", "mv /var/lib/unlock-ssh/ssh_host_ed25519_key.pub /tmp/pub")
                fails_with(machine, "jupiter-disks check", "has no SSH host key")
                machine.succeed("mv /tmp/pub /var/lib/unlock-ssh/ssh_host_ed25519_key.pub")
                root = "/dev/disk/by-partlabel/disk-first-root"
                machine.succeed("echo -n unknown > /run/unknown", f"printf %s '{passphrase}' | cryptsetup luksAddKey --batch-mode --key-file - {root} /run/unknown")
                fails_with(machine, "jupiter-disks check", "missing or unknown key")
                machine.succeed(f"echo '{passphrase}' | jupiter-disks renew-keys", "jupiter-disks check")
                machine.fail(f"cryptsetup open --test-passphrase --key-file /run/unknown {root}")

            with subtest("VM images are created once, with checksums"):
                create = "cd /var/lib/microvms/dns && ${pkgs.writeShellScript "create-images" "set -eu\n${jupiter.microvm.vms.dns.config.config.microvm.preStart}"}"
                machine.succeed("mkdir /var/lib/microvms/dns", create, "cd /var/lib/microvms/dns && blkid ssh-host-keys.img && echo kept >> ssh-host-keys.img", create)
                machine.succeed("cd /var/lib/microvms/dns && tail -c 5 ssh-host-keys.img | grep kept && ! ls *.new")
                assert "C" not in machine.succeed("${pkgs.e2fsprogs}/bin/lsattr /var/lib/microvms/dns | cut -d ' ' -f 1")

            with subtest("nothing can be replaced while both disks work"):
                fails_with(machine, "jupiter-disks replace /dev/sda < /dev/null", "No disk is missing")

            with subtest("the passphrase opens both disks over SSH"):
                fails_with(machine, "echo wrong | jupiter-disks ask-passphrase", "doesn't open")
                machine.succeed("jupiter-disks check", f"echo '{passphrase}' | jupiter-disks ask-passphrase")
                fails_with(machine, "jupiter-disks check", "renew-keys")
                stop(machine)
                client.start()
                client.wait_for_unit("multi-user.target", timeout=1800)
                machine = boot([FIRST, SECOND], tpm="jupiter")
                output = unlock_answers(UNLOCK_BOTH)
                assert passphrase not in output, output
                wait_until_running(machine)
                fails_with(machine, "echo wrong | jupiter-disks renew-keys", "doesn't open")
                machine.succeed(f"echo '{passphrase}' | jupiter-disks renew-keys", "jupiter-disks check")
                stop(machine)

            with subtest("without its TPM, Jupiter asks for the passphrase"):
                machine = boot([FIRST, SECOND], tpm=None)
                unlock_answers(UNLOCK_BOTH)
                wait_until_running(machine)
                fails_with(machine, "jupiter-disks check", "doesn't open with the TPM")
                fails_with(machine, f"echo '{passphrase}' | jupiter-disks renew-keys", "turned off")
                stop(machine)

            with subtest("another server with another network card can't open the disks, until they get new keys with the passphrase"):
                machine = boot([FIRST, SECOND], tpm="other", card="igb,mac=52:54:00:00:00:99")
                client.wait_until_succeeds("nc -z -w 2 ${address} ${unlockPort}", timeout=900)
                # Both disks ask only after their TPM key failed.
                client.wait_until_succeeds(f"{ssh} 'set -- /run/systemd/ask-password/ask.*; test $# = 2 && test -e /dev/tpmrm0 && ! ls /dev/mapper/crypt-*'", timeout=900)
                unlock_answers(UNLOCK_BOTH)
                wait_until_running(machine)
                # The address alone could be left over from before unlocking.
                machine.wait_until_succeeds("networkctl status wan0 | grep -F wan.network && ip -4 address show wan0 | grep -F ${address}", timeout=300)
                client.wait_until_succeeds("nc -z -w 2 ${address} 22", timeout=300)
                machine.succeed(f"echo '{passphrase}' | jupiter-disks renew-keys", "jupiter-disks check")
                stop(machine)

            with subtest("one disk alone waits for a person"):
                machine = boot([FIRST])
                client.succeed("rm -f /tmp/known_hosts")
                client.wait_until_succeeds("nc -z -w 2 ${address} ${unlockPort}", timeout=900)
                client.sleep(150)
                client.succeed(f"{ssh} 'test -e /dev/mapper/crypt-first && ! grep /sysroot /proc/mounts'")

            with subtest("starts with one disk after a yes"):
                start_with_one_disk(machine)
                assert machine.succeed("cat /home/private") == "private-data\n"
                # The large file makes btrfs add space, which it can't mirror now.
                machine.succeed("echo written-alone > /home/alone", "fallocate -l 2G /home/large", "sync")
                fails_with(machine, "jupiter-disks check", "is missing")
                stop(machine)

            with subtest("a disk that comes back can be repaired"):
                machine = boot([FIRST, SECOND], network=False)
                wait_until_running(machine)
                fails_with(machine, "jupiter-disks check", "only one copy")
                machine.succeed("btrfs scrub start -B /", "btrfs balance start -dconvert=raid1,soft -mconvert=raid1,soft /", "btrfs device stats --reset /", timeout=1800)
                machine.succeed("rm /home/large", "jupiter-disks check", "grep written-alone /home/alone")
                stop(machine)

            with subtest("the next start with one disk needs a person again"):
                machine = boot([FIRST, SPARE, ("small", "SMALL1")])
                start_with_one_disk(machine)

            with subtest("the replacement refuses the wrong disks and a wrong answer"):
                healthy = machine.succeed("lsblk -dnpro PKNAME $(realpath /dev/disk/by-partlabel/disk-first-root)").strip()
                spare = machine.succeed("realpath /dev/disk/by-id/ata-*_NEWDISK1").strip()
                small = machine.succeed("realpath /dev/disk/by-id/ata-*_SMALL1").strip()
                answers = f"printf '{passphrase}\\nerase\\n' | jupiter-disks replace"
                fails_with(machine, f"{answers} {healthy}", "is the healthy disk")
                fails_with(machine, f"{answers} {small}", "is smaller")
                fails_with(machine, f"{answers} {healthy}3", "isn't a whole disk")
                fails_with(machine, f"printf 'wrong\\nerase\\n' | jupiter-disks replace {spare}", "doesn't open")
                fails_with(machine, f"printf '{passphrase}\\nno\\n' | jupiter-disks replace {spare}", "Nothing was changed")
                machine.fail(f"blkid {spare}")

            with subtest("an interrupted replacement can be run again"):
                unlock_key = machine.succeed("cat /var/lib/unlock-ssh/ssh_host_ed25519_key.pub")
                for reached in ["test -e /dev/mapper/crypt-second", "dmesg | grep 'disk added'", "grep -q 'Copying the data' /run/replace.log"]:
                    machine.succeed(
                        f"printf '{passphrase}\\nerase\\n' > /run/answers",
                        "systemd-run --unit=replace -p StandardInput=file:/run/answers -p StandardOutput=file:/run/replace.log"
                        f" -p StandardError=inherit /run/current-system/sw/bin/jupiter-disks replace {spare}",
                    )
                    machine.wait_until_succeeds(reached, timeout=900)
                    machine.succeed("systemctl kill -s KILL replace")
                    machine.wait_until_succeeds("systemctl show -P ActiveState replace | grep -qx -e failed -e inactive", timeout=900)
                    machine.succeed("cat /run/replace.log; rm /run/replace.log; systemctl reset-failed replace || true")
                fails_with(machine, "jupiter-disks check", "isn't on both encrypted disks")

            with subtest("a restart during the replacement needs a person, and the replacement can be run again"):
                stop(machine)
                machine = boot([FIRST, SPARE])
                client.succeed("rm -f /tmp/known_hosts")
                start_with_one_disk(machine)
                spare = machine.succeed("realpath /dev/disk/by-id/ata-*_NEWDISK1").strip()

            with subtest("the replacement restores two copies and gives the new disk a key"):
                output = machine.succeed(f"printf '{passphrase}\\n' | jupiter-disks replace {spare} 2>&1", timeout=1800)
                print(output)
                assert "Continuing" in output and "All checks passed." in output and passphrase not in output, output
                assert unlock_key != machine.succeed("cat /var/lib/unlock-ssh/ssh_host_ed25519_key.pub")

            with subtest("a new version can be installed before the new disk is in the configuration"):
                # Linked by hand, because the VM's Nix database doesn't know the shared store.
                machine.succeed("ln -s ${updated} /nix/var/nix/profiles/system-2-link", "ln -sfn system-2-link /nix/var/nix/profiles/system")
                machine.succeed("NIXOS_INSTALL_BOOTLOADER=1 ${updated}/bin/switch-to-configuration boot", timeout=1800)
                stop(machine)

            with subtest("starts by itself from the new disk first"):
                machine = boot([SPARE, FIRST], network=False)
                wait_until_running(machine)
                machine.succeed("grep yes /etc/updated", "grep private-data /home/private", "grep written-alone /home/alone", "jupiter-disks check")
                stop(machine)

            with subtest("the new disk alone starts after a yes, without the old unlock key"):
                machine = boot([SPARE])
                client.succeed("rm -f /tmp/known_hosts")
                start_with_one_disk(machine)
                machine.succeed("grep written-alone /home/alone")
                assert client.succeed("awk '{ print $3 }' /tmp/known_hosts").strip() not in unlock_key

            with subtest("the erase command makes the disk unreadable and reports the missing one"):
                fails_with(machine, "echo erase | jupiter-disks erase-keys", "The first disk still has its keys")
                machine.fail(f"printf %s '{passphrase}' | cryptsetup open --test-passphrase --key-file - /dev/disk/by-partlabel/disk-second-root")
                fails_with(machine, "jupiter-disks check", "doesn't open with the TPM")
          '';
        });
    };
  };
}
