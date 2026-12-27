# Teleport

Last checked: 2026-12-27

The user's guide is [Add a machine to Teleport](../guides/add-teleport-machine.md).

- The control plane runs in Docker on the `access` VM. Each machine, `access` included, runs a
  native agent that connects to `teleport.cimbulka.net:443`. There is no enrollment broker.
- The control plane runs Teleport 19. The agents and `tbot` stay on nixpkgs' version 18, because
  nixpkgs has no 19. Teleport supports agents one major version behind the server, not ahead of it.
- `modules/hosts/jupiter/microvms.nix` creates a `<machine>-node` token for each public key in
  `deployment.teleportEnrollmentPublicKeys`. `access` applies the tokens when it starts, so it
  restarts before a machine with a new key. Don't run `tctl create` for these machines.
- Without a public key, a machine's agent and token are both left out.
- Jupiter gives each VM its private key at boot and reads its own from SOPS. Jupiter's DNS
  resolves the Teleport name to `ingress`'s internal address, so the TLS name stays the same.
- Agents keep the identity they were issued in `/var/lib/teleport`. Don't delete that volume
  to fix a join problem.
- `recovery.mode = "insecure"` is what Teleport requires for static keys. It doesn't turn off
  TLS. See Teleport's
  [static key docs](https://goteleport.com/docs/installation/agents/bound-keypair-static-keys/).
  Whoever has the key can join as that machine, so every machine has its own. Removing a
  token doesn't revoke an identity that was already issued.
- VMs register as `<role>.jupiter`, because Teleport matches registered names, not DNS. Not yet
  tested: whether `tsh ssh` and `ssh` through `tsh config` accept names with a dot.
- `jupiter`, `dns`, `ingress` and `monitoring` read the keys of Tycho, Anderson, Behemoth and
  Thoth, which are still stored under those names (`keyOwners` in the same file). When the user
  renames a key in the secrets file, remove its entry there.
- `identity`, `access`, `matrix` and `ai` have no key yet, so their agents are off.
- Traefik and Teleport run on different VMs. Jupiter creates the certificate between them once,
  in `/var/lib/teleport-origin-tls`. To replace it, delete that folder, restart
  `teleport-origin-tls` on Jupiter, then restart `access` and `ingress`.
- If Teleport is down, SSH to a VM by jumping through Jupiter, as in
  [Machines and VMs](machines.md).
- Removing a resource from the startup list doesn't delete it from Teleport.

After a change, check `tsh ls`, log in to each machine as `matyas`, and check that a machine
reconnects after a restart. `journalctl -u teleport` has the agent's errors.

## Doesn't start on an empty server

Found on 2026-12-27 by starting the control plane in Docker with this repository's settings and an
empty data folder. It stops with `role editor is not found`, on 18.11.10 and 19.0.2. The `matyas`
user in the startup resources has the built-in roles `editor` and `auditor`, and Teleport creates
those only after it has applied the startup resources. A server that has run before isn't affected.

**User decision (2026-12-27):** no fix with the image upgrades, because it looked like too much
complexity for an edge case. Two things worked in the test: creating the user with `tctl create -f`
after the start, and starting once without the user before adding it back.
