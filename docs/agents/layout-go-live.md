# Go-live of the new layout

Last checked: 2026-12-27

The new layout goes live with the reinstall in brief 4 of the
[cleanup roadmap](cleanup-roadmap.md). Input for brief 4. Delete this note, and the line in the
[deploy guide](../guides/deploy-server.md#install-from-scratch) that links to it, when the
reinstall is done.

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
  itself for Matrix discovery. The connector moves to `ingress` with the same token.
- **Cloudflare, AI gateway:** remove the public hostname `ai.cimbulka.net` and its Cloudflare Access
  policy.
- **Tailscale:** remove `tycho`, `anderson`, `behemoth` and `donnager`. In the policy, replace
  Behemoth with `ingress`. **User decision (2026-12-22):** the policy must not let `tag:vm`
  connect to `jupiter` or another `tag:vm` machine, because traffic between tailnet addresses
  skips Jupiter's rules.
  `check-vm-network` proves this only for SSH to Jupiter. In the DNS settings, replace
  Anderson's address with that of `dns`. Put the new address of `ingress` in
  `modules/microvms/dns.nix`, as in
  [Manual steps](../guides/manual-steps.md#1-point-tailscale-at-the-new-machines).
- **1Password:** rename the `tycho` entry in **Homelab AGE keys** to `jupiter`, and change the
  path in the [deploy guide](../guides/deploy-server.md#install-from-scratch).
- **Secrets file**, by the user: add keys for `identity`, `access`, `matrix` and `ai`, and their
  public halves in `modules/hosts/jupiter/default.nix`. Without the last two, Matrix alerts and
  the AI gateway don't work through Teleport. `donnager-teleport-enrollment-key` is unused. The
  other four keys can be renamed together with `keyOwners` in `microvms.nix`. Remove
  `synapse-oidc-client-secret`, `grafana-oidc-client-secret` and `litellm-oidc-client-secret`,
  which Jupiter now creates itself.
