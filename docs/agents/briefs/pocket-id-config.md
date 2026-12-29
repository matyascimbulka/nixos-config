# Brief: Pocket ID from the configuration

2026-12-27 · Sources: [Pocket ID REST API](https://pocket-id.org/docs/api), [Pocket ID hardening](https://pocket-id.org/docs/advanced/hardening#keep-the-admin-api-private), [image upgrades](image-upgrades.md), [go-live](../layout-go-live.md)

> **A brief, not a plan.** Implementer, change it like this:
> - **Sketch:** change it freely.
> - **Open questions:** answer them from the code or by testing, and log the answer under Changes.
> - **Decisions, Rejected:** if a reason no longer holds or new evidence turns up, stop. Tell the user what you found and what you propose, and wait for their OK.
> - **Intent, Constraints:** change them only when the user asks or agrees.
> - After an approved change, edit the section in place and log it under Changes.

## Intent
After a reinstall, Pocket ID sets itself up: its apps, its groups and the user's account come from this repository. The configuration also says which sites, and which of their paths, the internet can reach.

One PR on `feat/pocket-id-config`, built on `feat/image-upgrades`. `feat/encryption` then moves on top of it.

Done when:
- Tests prove which routes are public. A local Traefik with the generated configuration serves Pocket ID on both entry points, but `/api/admin/` and the AI gateway only on the private one.
- Against a local Pocket ID 3.4.0, the setup runs twice with the same result, undeclared apps and groups are gone, an undeclared person and their group memberships survive, and each app's generated secret works at the token endpoint.
- `jupiter` and its VMs build, and all suites pass.

## Constraints
- Public: `id`, `teleport`, `grafana`, `matrix`, `mas`, `element` and Matrix discovery on `cimbulka.net`. Private: `ai`, and `/api/admin` and `/api/signup/setup` on `id`. Signing in to a public site works without Tailscale.
- A route is private unless the configuration makes it public. Only the tunnel on `ingress` can reach the public entry point.
- The setup never deletes a person or changes an undeclared person's groups. If `matyas` exists with another ID, it fails with a clear message.
- After every run, each app has exactly one secret, the generated one, also when Pocket ID's database is older than the secret.
- The static API key reaches only `identity`, and each app's secret only `identity` and that app's VM. No secret is in the Nix store, a log or a process's arguments.
- It works just by deploying, also over an existing database. If the setup fails, its unit fails, but Pocket ID keeps running.
- Pushing, deploying, editing secrets and using the live server or the Cloudflare dashboard each need the user's explicit request.
- Guides and notes change in the same PR:
  - [Go-live](../layout-go-live.md): the tunnel's new address, and removing the public hostname `ai.cimbulka.net` with its Cloudflare Access policy.
  - [AI gateway](../ai-gateway.md): it is reachable only over Tailscale or Teleport.
  - [Manual steps](../../guides/manual-steps.md): step 3 goes away, step 2 becomes a sign-in link and a passkey, and step 7 gets the new group name.
  - [Edit secrets](../../guides/edit-secrets.md): the three client secrets go away.

## Decisions
- The configuration owns all apps and groups and deletes any it doesn't declare, by the user's choice over deleting only marked ones. Changes made in the web UI last until `identity` next starts.
- Of the people, it declares only `matyas`, because nothing here refers to anyone else, and deleting a person deletes their passkeys.
- `matyas` keeps the user ID in `ai-gateway.oidc.adminSubject`, and the apps keep their client IDs, so a reinstall needs no edits. The email is the one already in `modules/microvms/ingress.nix`.
- Matrix is open to every account. Grafana needs `grafana-admin` or `grafana-editor`, because anyone who can sign in sees the servers' logs. The AI gateway needs `ai-gateway`. `matyas` is in `grafana-admin` and `ai-gateway`.
- `grafana-admin` replaces the misspelled `grafan-admin`, and `grafana-editor` replaces `admin`, which gave only editor rights. Renaming is free while Pocket ID is empty.
- The setup uses `STATIC_API_KEY`, because it works before any account exists and doesn't expire. Personal API keys stay on for the user's own scripts.
- Jupiter generates the static key and the three client secrets once, because they are internal secrets, and SOPS is for those issued elsewhere.
- Teleport and Grafana stay public, because the user considers them secure enough for the internet. The AI gateway becomes private, because the user doesn't need it there.
- The admin API is private, because the static key has every admin right and never expires. The admin pages then work only over Tailscale or the local network.
- A separate entry point for the tunnel rather than a rule on the visitor's address, because tunnel traffic looks local to Traefik.
- The client IDs stay written in both `identity` and the app's VM, because the [composition principles](../module-composition.md) rule out automatic discovery between machines. A test proves that IDs and callback URLs match.
- One PR, because the user wants fewer of them.

## Rejected
- Pocket ID's Terraform provider, because it adds a tool, a state file to protect and a separate apply step.
- Blocking the admin API in the Cloudflare dashboard, because this repository couldn't show or test it.

## Open questions
- Pocket ID stores only a hash and a prefix of each secret, adds new ones next to the old, and limits how many an app can have. How does the setup replace an outdated secret without a moment when none works? Try it against a local 3.4.0.
- Does MAS use PKCE with Pocket ID? Its default is to use it when the provider supports it. Test a sign-in, and if it does, require PKCE for all three apps.
- Can `cloudflared` reach the new port on `ingress` while Tailscale and other VMs can't? Check the rules locally, and add a check through the real tunnel to the go-live.

## Sketch
- **Entry point:** a second TLS entry point, with its port open only to `ingress` itself. The public Pocket ID route leaves out `/api/admin`. The dashboard's addresses change at the go-live anyway, so they get the new port in the same edit.
- **Pocket ID:** typed options in its module, values in `identity`, and a oneshot service after the container that calls `localhost:1411`. Generate the secrets like `teleport-origin-tls`. The first sign-in uses `pocket-id one-time-access-token matyas` in the container.
- `tests/deployment/ingress.nix` expects one entry point, and other tests expect the three SOPS secrets and `grafan-admin`, so they change on purpose.

## Changes
- 2026-12-27: Built on `feat/pocket-id-config`, from `feat/image-upgrades` at `788df09910e9698426b2b816d18568de0d9c8e7e`.
- 2026-12-27: The user approved the design, with the groups, people and apps as `deployment.pocket-id` options. They also approved hiding `/api/signup/setup`, which creates the first admin, from the internet. Constraint edited.
- 2026-12-27: Answered: the setup adds the declared secret again and then deletes all others, because Pocket ID accepts the same secret twice. Checked every step against a local 3.4.0: the app's secret works the whole time.
- 2026-12-27: Answered: MAS uses PKCE, and so do Grafana and LiteLLM, so all three apps require it. Signed in as `matyas` in Docker with the generated settings: Grafana gave the Admin role and LiteLLM `proxy_admin`. MAS got through Pocket ID, but the lab had no Synapse, so creating the Matrix account is untested. A person without groups was refused by Grafana and the AI gateway, and let through to MAS.
- 2026-12-27: Answered: only `ingress` itself reaches port 8443. Checked in Docker with the generated rule, against another container and another machine. After that check, the port was also bound to `127.0.0.1`, which wasn't checked again in Docker. The check through the real tunnel is in the [go-live](../layout-go-live.md).
- 2026-12-27: Found: `/api%2Fadmin/users` got past a plain path check, because Pocket ID decodes the slash. The public route now refuses encoded slashes.
- 2026-12-27: The deployment and composition suites and `tests/runtime/pocket-id.sh` pass. `build-all` built Jupiter, its seven VMs and Home Manager in an x86-64 Linux container. `runtime-vm-network` passed as an aarch64 copy without KVM. It first failed, because `check-vm-network` expected to reach the tunnel's port from outside `ingress`, so that port is now published on `127.0.0.1` only. Nothing is deployed. Not tested: the setup on NixOS, the real tunnel, adding a passkey and real email.
- 2026-12-27: Found by reading, not tested or fixed: nothing makes Traefik trust the visitor's address that `cloudflared` passes on, so Pocket ID probably counts everyone who comes through the tunnel as one address. A stranger could then use up the sign-in limit for all of them. The old tunnel address on port 443 had the same gap.
