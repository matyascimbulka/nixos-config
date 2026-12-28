# Deploy the server

> **Don't deploy this branch to the running server yet.** It renames the server and all
> its VMs, and every renamed VM starts with empty disks. It goes live with the reinstall.
> Until then, deploy fixes from `main`, with the guide on `main`.

Jupiter is the only machine you deploy. Its configuration includes the seven VMs
(`dns`, `ingress`, `identity`, `access`, `matrix`, `ai` and `monitoring`), so one command
updates everything.

Run all commands on your Mac, from the root of this repository.

> You have confirmed the update command. Everything marked **untested** has not been confirmed
> on the real server yet.

## Update the running server

1. Check that the configuration evaluates:

   ```sh
   nix flake check --no-build --all-systems
   ```

2. Build on Jupiter and switch to the result:

   ```sh
   nix run nixpkgs#nixos-rebuild -- switch --target-host matyas@jupiter \
     --build-host matyas@jupiter --elevate=sudo --flake .#jupiter
   ```

   Your Mac can't build Linux systems, so Jupiter builds its own. `jupiter` is its
   Tailscale name. If Tailscale is down, use `matyas@188.40.66.246`.

3. Restart the VMs you changed. If you changed `access`, restart it first,
   because the others join Teleport through it (untested):

   ```sh
   ssh matyas@jupiter sudo systemctl restart microvm@access
   ssh matyas@jupiter sudo systemctl restart microvm@monitoring
   ```

   The switch should already restart a VM whose configuration changed. Until you
   have seen that happen, restart it yourself.

   `dns` and `ingress` are also in Tailscale. To log in to another VM without Teleport,
   jump through Jupiter (untested):

   ```sh
   ssh -J matyas@jupiter matyas@matrix.jupiter.internal.cimbulka.net
   ```

4. Check that everything runs (untested):

   ```sh
   ssh matyas@jupiter systemctl --failed
   ssh matyas@jupiter "systemctl status 'microvm@*'"
   ```

5. If you changed how the VMs connect to each other, check that the firewall still blocks
   everything else (untested). `-A` lets Jupiter use your SSH key while the command runs:

   ```sh
   ssh -A matyas@jupiter check-vm-network
   ```

To go back to the previous version, run step 2 with `--rollback` after `switch`
(untested). That restores the software and configuration, not the data.

## Install from scratch

> **This erases both disks, including the data of every VM.** There are no
> backups yet. Everything in [Manual steps](manual-steps.md) has to be done
> again afterwards.

Only the first install on encrypted disks has more to prepare, in
[Go-live of the new layout](../agents/layout-go-live.md).

This is for the current server. A new server also needs its own disk IDs in
`modules/hosts/jupiter/disko.nix`, network card and address in
`modules/hosts/jupiter/networking.nix`, and hardware report in
`modules/hosts/jupiter/facter.json`.

You need:

- Jupiter's SOPS age key, the private key that decrypts the server's secrets. It is
  in 1Password, in the **Homelab AGE keys** item, under **jupiter**. **Check that you
  can read it before you erase anything.** The server's own copy is at
  `/var/lib/sops-nix/key.txt`.
- The disk passphrase, in 1Password as **Jupiter disk passphrase**. For the first install, create
  it as a password of at least six random words, so that you can also type it by hand.
- The 1Password command-line tool, `op`, signed in.
- Your SSH key uploaded to Hetzner Robot.
- The server's TPM turned on in the BIOS. This must print `2`:

  ```sh
  ssh matyas@188.40.66.246 cat /sys/class/tpm/tpm0/tpm_version_major
  ```

These commands are for fish. Stay in the same window for all steps, because later ones use the
variables that earlier ones set.

1. Build everything while the server still runs, so that nothing can fail to build after the disks
   are erased (untested). The server builds its own system, and your Mac gets a copy. The copy
   needs your Mac password, because only an administrator may add unsigned files to Nix:

   ```sh
   set server ssh-ng://matyas@188.40.66.246
   set build .#nixosConfigurations.jupiter.config.system.build
   set disko (nix build --no-link --print-out-paths --eval-store auto --store $server $build.diskoScript)
   set system (nix build --no-link --print-out-paths --eval-store auto --store $server $build.toplevel)
   sudo SSH_AUTH_SOCK="$HOME/.1password/agent.sock" \
     nix copy --no-check-sigs --substitute-on-destination --from $server "$disko" "$system"
   ls -d "$disko" "$system"
   ```

   The last command must show both paths. If the server doesn't run any more, use another x86
   Linux machine with Nix as `server`.

2. In [Hetzner Robot](https://robot.hetzner.com), open **Servers**, choose the
   server, and open the **Rescue** tab. Choose Linux and your SSH key, and
   activate it. Restart the server within 60 minutes. The rescue system starts
   for one boot only.

3. Forget the server's old SSH identity and check that you can log in
   (untested), then log out again:

   ```sh
   ssh-keygen -R 188.40.66.246
   ssh root@188.40.66.246
   ```

4. Put the age key into a temporary folder with the same layout as the server's
   disk, and the disk passphrase into another one (untested). The last two commands must print `1`:

   ```sh
   set root (mktemp -d)
   set private (mktemp -d)
   install -d -m 755 "$root/var/lib/sops-nix"
   install -m 600 /dev/null "$root/var/lib/sops-nix/key.txt"
   install -m 600 /dev/null "$private/passphrase"
   op read "op://Private/Homelab AGE keys/jupiter/identity" > "$root/var/lib/sops-nix/key.txt"
   op read "op://Private/Jupiter disk passphrase/password" > "$private/passphrase"
   grep -c '^AGE-SECRET-KEY-' "$root/var/lib/sops-nix/key.txt"
   grep -c . "$private/passphrase"
   ```

5. Install (untested). This is the step that erases the disks:

   ```sh
   nix run --inputs-from . nixpkgs#nixos-anywhere -- --store-paths "$disko" "$system" \
     --disk-encryption-keys /tmp/disk-passphrase "$private/passphrase" \
     --extra-files "$root" --target-host root@188.40.66.246
   ```

   The server restarts into NixOS when it is done. Before that, it prints a line that starts with
   `Jupiter's SSH key for unlocking`. Save its `SHA256:` fingerprint, so that you can recognize the
   server when you type the disk passphrase.

6. Delete the temporary copies, also if the install failed (untested):

   ```sh
   rm -r "$root" "$private"
   ```

7. Log in with your own account (untested). Root login is disabled on the installed
   system, and every machine has a new SSH identity:

   ```sh
   for host in 188.40.66.246 '[188.40.66.246]:2222' jupiter dns ingress
     ssh-keygen -R $host
   end
   ssh matyas@188.40.66.246 systemctl --failed
   ```

   If the server doesn't come back, the disks have no TPM key yet.
   [Unlock Jupiter](disks.md#unlock-jupiter), then continue here. Type the passphrase only if SSH
   shows the fingerprint you saved in step 5.

8. Prove that the encryption works while there is no data to lose (untested):

   1. Check the disks. It must show the fingerprint you saved during the install:

      ```sh
      ssh matyas@188.40.66.246 sudo jupiter-disks check
      ```

      If they don't open with the TPM, the installer couldn't use it. Give them their keys, and
      check again:

      ```sh
      ssh -t matyas@188.40.66.246 sudo jupiter-disks renew-keys
      ```

   2. Restart. Jupiter must come back by itself:

      ```sh
      ssh matyas@188.40.66.246 sudo reboot
      ```

   3. Make the next start ask for the passphrase, and restart again. It asks for the passphrase
      first, so that a wrong one can't lock you out:

      ```sh
      ssh -t matyas@188.40.66.246 "sudo jupiter-disks ask-passphrase && sudo reboot"
      ```

   4. [Unlock Jupiter](disks.md#unlock-jupiter). Both disks are there, so it must not ask you to
      start with one.
   5. Give the disks new keys, check them, and restart once more. Jupiter must come back by itself:

      ```sh
      ssh -t matyas@188.40.66.246 "sudo jupiter-disks renew-keys && sudo jupiter-disks check && sudo reboot"
      ```

9. Work through [Manual steps](manual-steps.md) from top to bottom.
