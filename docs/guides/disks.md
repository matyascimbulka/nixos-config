# Jupiter's disks

Jupiter has two encrypted disks with the same data. Its TPM, a security chip in the server, opens
them, so Jupiter starts by itself. Nobody can read them in another computer. If the TPM can't open
them, Jupiter waits for the disk passphrase, which is in 1Password as **Jupiter disk passphrase**.

> **Untested:** these commands work in a test with virtual disks. Nobody has used them on the
> real server yet.

## Check the disks

```sh
ssh matyas@jupiter sudo jupiter-disks check
```

It also shows the fingerprint of the SSH key Jupiter uses while it waits for the passphrase. Save
that, because you can't ask for it while Jupiter waits.

## Unlock Jupiter

Do this when Jupiter doesn't come back after a restart.

1. In [Hetzner Robot](https://robot.hetzner.com), open the server's **Firewall** tab and allow
   incoming TCP port 2222. This also works while Jupiter is off.
2. Connect, and type the passphrase if it asks. One answer usually opens both disks:

   ```sh
   ssh -t -p 2222 root@188.40.66.246 unlock
   ```

   If SSH shows a fingerprint it doesn't know, compare it with the one you saved.
3. If a disk is missing or its replacement isn't finished, it tells you after about 20 seconds. Type
   `yes` to start anyway. This counts only for this start.
4. Block port 2222 again.

If Jupiter asks for the passphrase every time, the TPM lost its keys or is turned off, for example
after a BIOS update. Turn it on in the BIOS (ask Hetzner for a KVM console), then give the disks new
keys:

```sh
ssh -t matyas@jupiter sudo jupiter-disks renew-keys
```

If Hetzner replaces the mainboard, or the whole server except the disks, Jupiter asks for the
passphrase, because the new TPM doesn't have the keys. Unlock it as above, turn on the TPM if it is
off, then run `renew-keys` (untested on real hardware).

If port 2222 doesn't answer although Hetzner's firewall allows it, the new network card may need a
driver that Jupiter doesn't load before unlocking, or the server got another IP address. **Don't use
the install guide to fix this, because it erases both disks.** There are no written steps for this
yet, so ask for help first.

## Replace a broken disk

Don't deploy while a disk is missing, because the boot files can't be installed on it.

1. Find out which disk is broken, `first` or `second`. If Jupiter runs, `jupiter-disks check` tells
   you. Otherwise `unlock` names the disk that still opens, so the broken one is the other. Its
   serial number is the end of its ID in `modules/hosts/jupiter/disko.nix`. **Give Hetzner the right
   number, because the other disk has your only copy.** Turn Jupiter off and ask Hetzner to replace
   the broken disk. Nobody can read the old one without this server.
2. [Unlock Jupiter](#unlock-jupiter) and start it with one disk.
3. Find the new disk. It is the one without `crypt` below it. Note its serial number:

   ```sh
   ssh matyas@jupiter lsblk -o NAME,TYPE,MODEL,SERIAL,SIZE
   ```

4. Set it up. The command shows which disk it will erase and asks before it does anything:

   ```sh
   ssh -t matyas@jupiter sudo jupiter-disks replace /dev/sdX
   ```

   Copying can take hours. Before it starts, the command makes a new SSH key for unlocking and shows
   its fingerprint. Save that. If the copying stops, run the same command again. When it says
   **All checks passed**, the new disk opens with the TPM too.

   If Jupiter restarts before that, it waits for you. Forget its old SSH key with
   `ssh-keygen -R '[188.40.66.246]:2222'`, then [unlock it](#unlock-jupiter) and compare the
   fingerprint with the last one the command showed. Find the new disk by its serial number, because
   its name can change, and run the command again.
5. Jupiter now has a new SSH key for unlocking. Replace the old one while you can still ask
   Jupiter for it:

   ```sh
   ssh-keygen -R '[188.40.66.246]:2222'
   ssh matyas@jupiter sudo cat /var/lib/unlock-ssh/ssh_host_ed25519_key.pub \
     | sed 's/^/[188.40.66.246]:2222 /' >> ~/.ssh/known_hosts
   ```

6. Put the ID of the new disk into `modules/hosts/jupiter/disko.nix`. The next replacement and the
   next reinstall need it. Deploying works without it.

If the old disk comes back by itself instead, for example after a loose cable, its data is out of
date. Update it, make second copies of what was written without it, and clear the counted errors.
The first command can take hours:

```sh
ssh matyas@jupiter sudo btrfs scrub start -B /
ssh matyas@jupiter sudo btrfs balance start -dconvert=raid1,soft -mconvert=raid1,soft /
ssh matyas@jupiter sudo btrfs device stats --reset /
ssh matyas@jupiter sudo jupiter-disks check
```

## Give the server back

This makes both disks unreadable for good, also with the passphrase. Do it last, just before you
cancel the server:

```sh
ssh -t matyas@jupiter sudo jupiter-disks erase-keys
```

If a disk is missing, the command says so and that disk keeps its keys, so the passphrase can still
open it. Then turn the server off.
