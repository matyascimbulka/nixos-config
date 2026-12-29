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
1. **Encryption and reinstall.** Encrypted disks, unlocking over SSH, a disk replacement command, a monthly scrub, VM images with checksums, and the reinstall guide. Builds on `new-layout`, once both parts of [its brief](new-layout.md) are in it. Done when: `jupiter` builds, all suites pass, and a VM test with two disks proves an unattended reboot, a start with one disk after a `yes`, and a disk replacement. One packaged command, ready for the go-live, checks the encryption on the real server.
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
- Protect against a disk leaving the server, such as a failed one Hetzner swaps, because that is the realistic case. Someone who takes the whole server, or breaks into the running one, isn't covered.
- Each disk is encrypted with LUKS, and the server's TPM opens it, because then no key is on a disk and both disks together can't be read elsewhere. The key isn't tied to the BIOS or boot files, because their updates would lock Jupiter.
- A passphrase typed over SSH during boot also opens both disks, because the TPM can be reset or turned off. It uses the user's existing SSH key.
- One command on Jupiter sets up a replacement disk with its own TPM key and restores RAID1. The disk that stays keeps its key, because the removed one holds nothing that opens it. Its code is next to Jupiter's disk configuration.
- One command erases the keys before the server is cancelled, because the server itself can read them.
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
- A key on a small unencrypted partition of the other disk, which was built first, because both disks together could then be read anywhere. Keeping it next to the TPM would keep that weakness.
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
Per disk: BIOS boot, `/boot`, LUKS with btrfs RAID1 on top. Use `boot.initrd.luks.devices.<name>` with `tpm2-device=auto` in `crypttabExtraOpts`. Run the unlock SSH on its own port, so its host key doesn't clash with the normal one, and replace that key too after a swap. Pass the passphrase with nixos-anywhere's `--disk-encryption-keys`, as in `docs/pella-storage.md` on `feat/workstation`. Create images with `autoCreate = false` and one script before `microvm@<vm>` starts, which the backups work can extend with restoring. `services.btrfs.autoScrub` covers the scrub.

## Changes
- 2026-12-23: Part 1 built on `feat/encryption`, from `feat/image-upgrades` at `788df09910e9698426b2b816d18568de0d9c8e7e`. It was moved there from `feat/routed-network` on 2026-12-27. There is no `new-layout` branch; `feat/routed-network` holds both parts of that brief.
- 2026-12-23: The user approved the design. Two parts of it aren't in the decisions above: `jupiter-disks ask-passphrase` and `renew-keys`, because Jupiter never asks for the passphrase while both keys work, so the unlock couldn't be proven at the go-live. The other subcommands are `check`, `replace` and `erase-keys`.
- 2026-12-23: The user said that Hetzner's firewall blocks port 2222, the unlock port, and that they can open it even while the server is off.
- 2026-12-23: The user wants no extra work for VM images, because the reinstall starts without any. So there is no separate script: `microvm.preStart` creates a missing image, and microvm.nix, which would turn checksums off, then finds it. It never touches an existing one. The backups work can extend it.
- 2026-12-23: Answered: btrfs starts with one disk only when mounted with `degraded`, and udev holds the start back until then. The `unlock` command mounts it that way once, after a `yes`, and the normal start continues. Without a person it waits forever.
- 2026-12-23: Answered: disko can't create both key partitions before it encrypts a disk, because it finishes one disk first. It encrypts both with the passphrase, and a hook then writes the keys.
- 2026-12-23: Answered: `/boot` stays usable with one `/boot` per disk and `mirroredBoots`. GRUB finds each disk by a fixed partition table ID.
- 2026-12-23: Answered: `nixos-install` runs the activation script before it installs GRUB, so activation creates the unlock host key in time.
- 2026-12-23: Answered: a rebuild works after a swap, before the new disk's ID is in the configuration. While a disk is missing, installing the boot files should fail, so nothing can be deployed then; that comes from reading `install-grub.pl`, not from a test.
- 2026-12-23: The review found that `ask-passphrase` erased the keys without testing the passphrase, and that the repair of a disk that comes back was incomplete. Both are fixed.
- 2026-12-23: Part 1's "done when" is met: every build and evaluation suite passes, and `runtime-jupiter-disks` proves the three disk cases. The command for the real server is `jupiter-disks check`. Not proven: nixos-anywhere, a full installation, the real server, and the commands in the guides.
- 2026-12-23: Still open: whether Anderson is the nameserver for all tailnet lookups. The user checks it before the install.
- 2026-12-23: The user turned on the server's TPM (version 2.0) and approved replacing the keys on the disks with it. The key partitions are gone, a start with one disk needs only a `yes`, and the passphrase is needed only when the TPM can't be used. The entries above about key partitions describe the first version.
- 2026-12-23: The checks for "done when" pass again with the TPM. Not proven: whether the installer can use the server's TPM, and `replace` while the TPM is off or was reset.
- 2026-12-23: Still open: after a mainboard swap, SSH doesn't work, because the network configuration matches the old card's MAC address.
- 2026-12-28: Resolved, the mainboard swap: the user approved matching any physical Ethernet card instead of the MAC address, with the drivers `e1000e`, `igb`, `igc` and `r8169` in the initrd. `runtime-jupiter-disks` starts once with another card and TPM. A card that needs another driver still can't be used for unlocking.
