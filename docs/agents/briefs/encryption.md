# Brief: Encryption and reinstall

2026-12-22 · Sources: [cleanup roadmap](../cleanup-roadmap.md), section 4 and security finding 3; [go-live of the new layout](../layout-go-live.md)

> **A brief, not a plan.** Implementer, change it like this:
> - **Sketch:** change it freely.
> - **Open questions:** answer them from the code or by testing, and log the answer under Changes.
> - **Decisions, Rejected:** if a reason no longer holds or new evidence turns up, stop. Tell the user what you found and what you propose, and wait for their OK.
> - **Intent, Constraints:** change them only when the user asks or agrees.
> - After an approved change, edit the section in place and log it under Changes.

## Intent
Make a disk that leaves Jupiter unreadable, while Jupiter still reboots by itself. Prepare the reinstall that puts this and the new layout live.

Built as 2 PRs from this brief:
1. **Encryption and reinstall.** Encrypted disks, unlocking over SSH, a disk replacement command, a monthly scrub, VM images with checksums, and the reinstall guide. Builds on `new-layout`, once both parts of [its brief](new-layout.md) are in it. Done when: `jupiter` builds, all suites pass, and a VM test with two disks proves an unattended reboot, a start with one disk after typing the passphrase, and a disk replacement. One packaged command, ready for the go-live, checks the encryption on the real server.
2. **Disk alert.** A Matrix alert for btrfs errors or a missing disk. Builds on `main` after the reinstall. Done when: a simulated fault triggers the alert in a test.

## Constraints
- With both disks present, Jupiter boots without a person or a network.
- One disk alone reveals no data, disk key or passphrase that opens it. Its unencrypted `/boot` may hold only the boot files and an SSH host key used solely for unlocking.
- The passphrase is its own item in 1Password. It never appears in the repository, the Nix store, command arguments or logs.
- Everything is built and tested before the install starts. With `--build-on remote`, nixos-anywhere builds the system only after erasing the disks.
- Installing, deploying, editing secrets and using the live server, also as a builder, each need the user's explicit request.
- The replacement command shows which disk it will erase, asks for confirmation, refuses the healthy disk, and can be run again after an interruption.
- An existing VM image is never recreated or overwritten.
- The guides, notes and roadmap are updated in the same PR.

## Decisions
- Protect against a disk leaving the server, such as a failed one Hetzner swaps, because that is the realistic case. Someone who takes both disks or the whole server, or breaks into the running one, isn't covered.
- Each disk is encrypted with LUKS, and its key is on a small unencrypted partition of the other disk, because this needs no TPM, second server or network, and NixOS supports a raw partition as a key.
- A passphrase typed over SSH during boot also opens both disks, because after a disk failure the other disk's key is gone. It uses the user's existing SSH key.
- One command on Jupiter sets up a replacement disk, restores RAID1 and gives **both** disks new keys, because the removed disk still holds the old key of the one that stayed. Its code is next to Jupiter's disk configuration.
- One command erases the keys before the server is cancelled, because both disks together can be read.
- A monthly btrfs scrub, because it repairs damaged copies from the other disk.
- VM images keep checksums from the start, because microvm.nix turns them off and a scrub couldn't repair VM data. It also saves [the backups brief](backups.md) a risky conversion of live data. Slower random writes are accepted there.
- Install right away, without overwriting the disks first, because the user has no evidence of a leak and doesn't want the downtime.
- `jupiter` gets a new age key, but the secrets stay the same, because the user accepts the risk: the old key may still be recoverable from the old disks, and it opens older versions of `sops.yaml` in Git, which hold the same values.
- Go live in three pieces, because the user wants it prepared in advance and accepts services being offline for days:
  1. Prepare: builds, tests, age key, passphrase, missing Teleport keys. The old server keeps running.
  2. Install, then prove the unattended reboot and the SSH unlock while there is no data to lose.
  3. Bring services back in the order of the [manual steps](../../guides/manual-steps.md).
- Switch the Cloudflare Tunnel only after the Pocket ID admin exists, because until then the first visitor could become admin.
- The alert is a separate PR, because the user wants it after the reinstall. It reaches nobody before manual step 7.

## Rejected
- TPM, because Linux finds none on the live server. It may only be turned off in the BIOS; nobody checked.
- Tang, because the user doesn't want another server.
- A Cloudflare Worker that hands out the key, for now, because it needs custom security code and makes every reboot depend on Cloudflare. It can be added later without a reinstall, because LUKS allows several keys.
- Encrypting each VM's disk instead, because Jupiter would still need the keys to start the VMs.
- Overwriting the disks first (roughly 8 hours) or replacing every secret, by the user's choice.
- SMART monitoring, because encryption doesn't depend on it.

## Open questions
- Does btrfs start with one disk after the passphrase is typed, and what does that need? It normally refuses an incomplete RAID1. Test in a VM. It must not happen without a person, or the two copies could drift apart.
- Can disko create both key partitions before it encrypts either disk? Test with two virtual disks.
- How does `/boot` stay usable when either disk is missing? GRUB boots in BIOS mode, so try one `/boot` per disk with `mirroredBoots`.
- When is the SSH host key for unlocking created, so that the first boot already has it? Check the install order in nixos-anywhere.
- Does a rebuild work after a swap, before the new disk's ID is in the configuration? Test it with the replacement command.
- Is Anderson the nameserver for all tailnet lookups? The user checks this in Tailscale before the install, because devices could lose DNS.

## Sketch
Per disk: BIOS boot, `/boot`, key partition, LUKS with btrfs RAID1 on top. Use `boot.initrd.luks.devices.<name>` with `keyFile`, `keyFileSize` and `keyFileTimeout`. Run the unlock SSH on its own port, so its host key doesn't clash with the normal one, and replace that key too after a swap. Pass the passphrase with nixos-anywhere's `--disk-encryption-keys`, as in `docs/pella-storage.md` on `feat/workstation`. Create images with `autoCreate = false` and one script before `microvm@<vm>` starts, which the backups work can extend with restoring. `services.btrfs.autoScrub` covers the scrub.

## Changes
