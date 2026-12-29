# Jupiter's disks

Last checked: 2026-12-23

The user's side is in [the disks guide](../guides/disks.md). The code is `disko.nix`,
`disk-unlock.nix` and `disks-command.nix` in `modules/hosts/jupiter/`.

## Decisions

- **User decision (2026-12-22):** the encryption protects against a disk that leaves the server,
  such as a failed one Hetzner swaps. Someone who takes the whole server, or breaks into the running
  one, isn't covered. Both disks without the server are covered since the TPM.
- **User decision (2026-12-23):** each disk is encrypted with LUKS, and the server's TPM opens it. A
  passphrase, typed over SSH with the user's normal key, is the fallback. This replaced keys on the
  other disk, because with those, both disks together could be read anywhere. The user turned the TPM
  on in the BIOS that day; it is version 2.0.
- The TPM key isn't tied to PCRs, because BIOS, kernel and GRUB updates would then lock Jupiter. So
  anyone who can boot this server can open the disks, which the first decision accepts.
- **User decision (2026-12-22):** no Tang (the user doesn't want another server), no overwriting of
  the old disks first and no SMART monitoring. A Cloudflare Worker that hands out the key was
  rejected for now; it could be added later, because LUKS allows several keys.
- **User decision (2026-12-22):** Jupiter must never start with one disk without a person, or the
  two copies could drift apart. So `degraded` must never be a mount option or a kernel parameter.
- **User decision (2026-12-23):** Hetzner's firewall blocks the unlock port, 2222. The user opens it
  only to unlock, which also works while the server is off.
- **User decision (2026-12-22):** VM images keep btrfs checksums, although random writes are slower,
  because a scrub can't repair data without them.

## How it works

- `/boot/first` and `/boot/second` are unencrypted, one per disk. They hold kernels, GRUB and the
  SSH host key for unlocking. Nothing else secret may go into `boot.initrd.secrets`.
- disko encrypts both disks with the passphrase, and a hook runs `jupiter-disks renew-keys`, which
  adds the TPM keys. If the installer can't use the TPM, the install goes on, the first start asks
  for the passphrase, and `renew-keys` adds them later.
- LUKS slot 0 is the passphrase, and one other slot belongs to the TPM. `check` fails on any other
  slot. It tests the TPM with cryptsetup's systemd plugin, which nixpkgs' cryptsetup finds only
  through `LD_LIBRARY_PATH`.
- systemd-cryptenroll takes a key of another or a cleared TPM for its own and changes nothing. So
  `renew-keys` first removes every key except the passphrase, but only if there is a TPM.
- A cleared TPM, one that is off, or another mainboard makes both disks ask for the passphrase. One
  answer opens both, because systemd caches it.
- `networking.nix` matches any physical Ethernet card, because a mainboard swap changes the MAC
  address and maybe the card. The initrd has only the drivers listed there and the one in
  `facter.json`, so a card that needs another one can't be used for unlocking. With two physical
  cards, both match but only one becomes `wan0`, so SSH after unlocking and the VMs' internet can
  fail if the cable is in the other.
- Partitions are found by label and disks by a fixed partition table ID, `deployment.diskGuids`.
  A replacement disk gets both, so the configuration works before it names the new disk. systemd has
  no link for that ID, so `disko.nix` adds a udev rule and the installer gets a symlink.
- udev holds back an incomplete btrfs RAID, so a start with one disk waits forever. `unlock` mounts
  it once with `degraded`. After that the kernel reports it as complete, and the normal start
  continues. The same happens after a restart during `replace`, when both disks are open but btrfs
  still counts the old one, so `unlock` asks btrfs instead of counting disks.
- After a start with one disk, new data can have a single copy. A scrub doesn't add the second one,
  so both `replace` and the repair in the guide also run a balance.
- `replace` removes the missing disk from the RAID last, so an interrupted run still counts as
  incomplete, and running it again continues.
- While a disk is missing, a deploy fails when it installs GRUB on that disk (read in
  `install-grub.pl`, not tested).
- The old disk still opens with this TPM, but only in this server.
- The unlock host key is created during activation, which `nixos-install` runs before it installs
  GRUB. It is replaced with the disk, because the old disk still has it.
- microvm.nix creates images without checksums, but only if they don't exist. `microvm.preStart` in
  `modules/platforms/microvm.nix` creates them first.
- `runtime-jupiter-disks` proves the rest in a VM with two disks. See
  [the testing guide](../../tests/README.md#runtime-tests).
