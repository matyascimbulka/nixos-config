# Machines and VMs

Last checked: 2026-12-22

**User decision (2026-12-22):** names say what a machine is, because the old names from
*The Expanse* couldn't be inferred. VMs are named by role. Hardware is named after solar
system objects: inner system for personal devices, outer for remote servers, with distance
and size hinting at the machine's.

`jupiter` is the only server: an i7-7700 (4 cores, 8 threads), 64 GiB RAM and two 4 TB HDDs, which
are [encrypted and mirrored](disks.md). Until the reinstall, the live server still runs the old layout
from `main`; see [Go-live of the new layout](layout-go-live.md).

| VM | Runs |
| --- | --- |
| `dns` | Blocky, DNS for tailnet devices |
| `ingress` | Traefik, Cloudflare Tunnel |
| `identity` | Pocket ID |
| `access` | Teleport control plane |
| `matrix` | Synapse, MAS, Hookshot, Element Web |
| `ai` | LiteLLM and the Claude bridge |
| `monitoring` | Prometheus, Loki, Tempo, Grafana |

- **User decision (2026-12-22):** seven VMs, because microvm.nix restarts a VM only when its
  own system changes. `dns` is apart from `ingress` so route changes don't interrupt DNS, and
  `identity` is apart from `access` so a Pocket ID update doesn't cut Teleport sessions. A
  nixpkgs update can still restart every VM.
- **User decision (2026-12-22):** turning the AI gateway, Grafana MCP or a Teleport agent on or
  off may also change `access`, which holds their Teleport roles and tokens. It happens rarely.
- VMs only `want` Jupiter's DNS and secrets units, because with `requires` a restart of either
  would restart every VM. So a VM doesn't restart when a secret changes, and keeps the old
  value until someone restarts it.
- **User decision (2026-12-22):** only `jupiter`, `dns` and `ingress` join Tailscale, because
  tailnet devices connect to them directly.
- Internal names are `<role>.jupiter.internal.cimbulka.net`. They work on Jupiter and its VMs,
  not in the tailnet. Without Teleport, use
  `ssh -J matyas@jupiter matyas@<role>.jupiter.internal.cimbulka.net`.
- Every route to an application is in `modules/microvms/ingress.nix`, and the application's
  VM publishes the matching port. Traefik has no access to a Docker socket.
- The internet reaches only routes on Traefik's `tunnel` entry point, port 8443, which only the
  Cloudflare connector on `ingress` itself can open. It is published on `127.0.0.1` only, so
  `check-vm-network` doesn't expect to reach it. A route without `public` there is private.
- Each VM has its own link to Jupiter, and there is no bridge or DHCP. Jupiter forwards only the
  connections VMs declare in `connectsTo`, plus their traffic to the internet, and drops packets
  that don't come from the link's own address. The whole policy is pinned in
  `tests/deployment/network.nix`.
- That source check is its own nftables table, because NixOS's reverse path check is `loose` and
  accepts another VM's address.
- Packets for a VM that is off are refused, because they would otherwise leave through `wan0`.
- Traffic between the Tailscale addresses of `jupiter`, `dns` and `ingress` skips these rules.
  Only each machine's firewall on `tailscale0` and the Tailscale policy limit it, and the policy
  isn't in this repository.
- `ingress` ignores Tailscale's DNS settings and uses Jupiter's DNS, because it can't reach `dns`
  directly.
- On Jupiter itself, VMs can use only DNS, and `monitoring` also its metrics. SSH to Jupiter
  is open on `wan0` and `tailscale0`, not on the links to the VMs.
- Pocket ID and MAS trust proxy headers only from the address of `ingress`, because another VM
  could otherwise fake client addresses.
- Loki takes logs, queries and deletions on one port without a login, and every VM has to send
  logs there. So a compromised VM can still read all logs and ask for deletions.
- `check-vm-network` on Jupiter proves these rules from inside the VMs. A blocked UDP packet gives no
  answer, so it asks Jupiter's connection tracking which ones passed. Use it after a change to
  them. `-A` is needed, because it logs in to the VMs with your key:
  `ssh -A matyas@jupiter check-vm-network` (untested on the real server).
- The Docker `proxy` network uses `10.88.0.0/24`. Docker picks its other networks from
  `172.17`–`172.31` and `192.168`, so a fixed range there could already be taken on first boot.
- Memory adds up to 13.5 GiB. On 2026-12-30, `matrix`, `access` and `ai` were lowered to
  about 1.7 to 2.3 times their peak use, from at most a few days of data. Compare `ai` and `monitoring`
  with real usage again around 2027-01-13, because `monitoring` was still filling its retention.
- Don't give a VM exactly 2048 MiB, because QEMU can
  [hang at that size](https://github.com/microvm-nix/microvm.nix/issues/171).
