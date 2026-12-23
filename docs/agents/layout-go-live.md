# Go-live of the new layout

Last checked: 2026-12-27

The new layout and [the encrypted disks](disks.md) go live with one reinstall. Delete this note when
it is done.

## Order

**User decision (2026-12-22):** three pieces, prepared in advance. Services may be offline for days.

1. **Prepare**, while the old server keeps running: the age key and the secrets file below, the disk
   passphrase, whether Anderson is the nameserver for all tailnet lookups, and step 1 of
   [Install from scratch](../guides/deploy-server.md#install-from-scratch), which builds everything.
2. **Install**, then prove the restart and the unlocking while there is no data to lose. These are
   the other steps of the same guide. Hetzner's firewall must block port 2222 except while unlocking.
3. **Bring services back** in the order of the [manual steps](../guides/manual-steps.md), with the
   Cloudflare Tunnel only after its step 2.

## Old data

**User decision (2026-12-22):** nothing moves. The reinstall deletes all data on the old server,
because it holds nothing the user wants to keep, and every VM starts empty.

## Check the VM network

After the reinstall, run `ssh -A matyas@jupiter check-vm-network` when all VMs are up. It proves
security findings 1 and 2 of the roadmap fixed, except for Loki, as in
[Machines and VMs](machines.md). A line with `unknown` means that a service wasn't running, so
the command fails. Start that service and run it again.

## Check the services

The image upgrades were tested in Docker on the user's Mac, not on the server. After the
[manual steps](../guides/manual-steps.md), check:

- Sign-in to Grafana, Matrix and the AI gateway through Pocket ID.
- A test email from Pocket ID.
- `tsh ls` shows every machine with a key, and a Grafana alert reaches Matrix.
- From a device without Tailscale: signing in to Grafana works, <https://ai.cimbulka.net> doesn't
  open, and <https://id.cimbulka.net/api/admin/users> gives a 404. This proves that the tunnel uses
  port 8443, because on 443 the last one gives another error.
- From a device with Tailscale: `curl -k --max-time 5 https://ingress:8443` doesn't connect.
- `sudo systemctl status pocket-id-setup` on `identity` shows no failure.
- The checks in the [Matrix](matrix.md) and [AI gateway](ai-gateway.md) notes.

## Changes outside this repository

- **Cloudflare Tunnel:** change the origin of each public hostname from
  `https://behemoth.internal.cimbulka.net:443` to `https://localhost:8443`. Set its **Origin Server
  Name** to the public hostname and keep origin TLS verification on. The public hostnames are `id`,
  `teleport`, `grafana`, `matrix`, `mas` and `element` under `cimbulka.net`, and `cimbulka.net`
  itself for Matrix discovery. The connector moves to `ingress` with the same token. Do this only
  after the Pocket ID admin exists.
- **Cloudflare, AI gateway:** remove the public hostname `ai.cimbulka.net` and its Cloudflare Access
  policy.
- **Tailscale:** remove `tycho`, `anderson`, `behemoth` and `donnager`. In the policy, replace
  Behemoth with `ingress`. **User decision (2026-12-22):** the policy must not let `tag:vm`
  connect to `jupiter` or another `tag:vm` machine, because traffic between tailnet addresses
  skips Jupiter's rules.
  `check-vm-network` proves this only for SSH to Jupiter. In the DNS settings, replace
  Anderson's address with that of `dns`. If Anderson is the nameserver for all lookups, remove
  it there before the reinstall, or tailnet devices could lose DNS while Jupiter is offline.
  Put the new address of `ingress` in `modules/microvms/dns.nix`, as in
  [Manual steps](../guides/manual-steps.md#1-point-tailscale-at-the-new-machines).
- **Age key**, by the user: make a new key for `jupiter`, save it as `jupiter` in **Homelab AGE
  keys** in 1Password, replace Tycho's public key in `.sops.yaml` and re-encrypt the secrets
  file. Do this only on the new layout's branch. The live server deploys from `main` and needs
  the `tycho` key until the reinstall. The
  [deploy guide](../guides/deploy-server.md#install-from-scratch) already uses `jupiter`.
- **Secrets file**, by the user: add keys for `identity`, `access`, `matrix` and `ai`, and their
  public halves in `modules/hosts/jupiter/default.nix`. Without the last two, Matrix alerts and
  the AI gateway don't work through Teleport. `donnager-teleport-enrollment-key` is unused. The
  other four keys can be renamed together with `keyOwners` in `microvms.nix`. Remove
  `synapse-oidc-client-secret`, `grafana-oidc-client-secret` and `litellm-oidc-client-secret`,
  which Jupiter now creates itself.
