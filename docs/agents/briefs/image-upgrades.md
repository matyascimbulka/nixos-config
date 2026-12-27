# Brief: Container image upgrades

2026-12-27 · Sources: [go-live of the new layout](../layout-go-live.md), [Pocket ID v3 upgrade guide](https://pocket-id.org/docs/setup/upgrade-to-v3), [PostgreSQL image notes on `PGDATA`](https://github.com/docker-library/docs/blob/master/postgres/README.md#pgdata), [Teleport 19 changelog](https://github.com/gravitational/teleport/blob/branch/v19/CHANGELOG.md), [Traefik 3.8 migration](https://doc.traefik.io/traefik/v3.8/migrate/v3/)

> **A brief, not a plan.** Implementer, change it like this:
> - **Sketch:** change it freely.
> - **Open questions:** answer them from the code or by testing, and log the answer under Changes.
> - **Decisions, Rejected:** if a reason no longer holds or new evidence turns up, stop. Tell the user what you found and what you propose, and wait for their OK.
> - **Intent, Constraints:** change them only when the user asks or agrees.
> - After an approved change, edit the section in place and log it under Changes.

## Intent
Start the reinstalled server on current container images, taking the major upgrades while every database is empty. Synapse and MAS also move to one shared PostgreSQL.

One PR. Built on `feat/image-upgrades`, from `feat/routed-network` at `59fabd7dcb45fcb47e2629667c85207baa19ce72`. `feat/encryption` then moves on top of it. Done when: every image has the version below, `jupiter` and its VMs build, all suites pass, and each open question about a container is answered by starting that container in Docker on the user's Mac.

| Image | From | To |
| --- | --- | --- |
| Pocket ID | 2.19.1 | 3.4.0 |
| Teleport control plane | 18.11.10 | 19.0.2 |
| PostgreSQL, all | 17.9 and 17.10 | 18.7 |
| Traefik | 3.7.17 | 3.8.3 |
| Synapse | 1.163.0 | 1.167.1 |
| MAS | 1.29.0 | 1.31.1 |
| Hookshot | 7.6.2 | 7.7.0 |
| Element Web | 1.12.35 | 1.12.38 |
| LiteLLM | 1.111.1 | 1.115.1 |
| CLIProxyAPI | 8.1.8 | 8.1.38 |

## Constraints
- Pocket ID stays on SQLite, on its own volume. A test proves that nothing sets `DB_CONNECTION_STRING`.
- This goes live only with the reinstall. It doesn't migrate Pocket ID 2 or PostgreSQL 17 data, so it must not reach `main`, which the old server deploys from, before then.
- Pocket ID still sends email, and unverified users can still sign in, as now.
- Synapse and MAS keep separate databases, users and passwords. Neither can read the other's database, and nothing outside the `matrix` VM can reach PostgreSQL.
- Synapse and MAS still refuse to create a missing password or key next to an existing database. The current checks look for `PG_VERSION` where PostgreSQL 18 no longer puts it, and MAS's must now look on the shared database's volume.
- The shared database follows the [composition principles](../module-composition.md): one owner, and storage assigned by the `matrix` VM's profile.
- Images pinned by digest stay pinned by digest.
- Deploying, editing secrets and using the live server each need the user's explicit request.
- Guides and notes change in the same PR: the Teleport tag in [Add a machine](../../guides/add-teleport-machine.md), Pocket ID's new first-run pages in [Manual steps](../../guides/manual-steps.md), and the databases in [Matrix](../matrix.md).

## Decisions
- Pocket ID 3 now, because the reinstall starts it empty, so the one-way upgrade of v2 data isn't needed.
- Teleport 19 rather than 18.11.14, because the user chose it for the empty cluster. The agents and `tbot` stay at nixpkgs' 18.10.0, because nixpkgs has no Teleport 19. Teleport supports agents one major behind the server.
- PostgreSQL 18.7, because a new major costs nothing while the databases are empty and a dump and restore later.
- One PostgreSQL for Synapse and MAS, because the user wants fewer database servers and both run on the `matrix` VM. LiteLLM keeps its own on `ai`.
- `EMAIL_VERIFICATION=optional`, because Pocket ID's own upgrade turns our current setting into that.
- Pocket ID's API keys are on, because the user wants to manage it from scripts and AI assistants. The other optional features stay off, because nothing here uses them. This takes `ENABLED_FEATURES=["apiKeys"]`, because `UI_CONFIG_DISABLED=true` makes the settings page read-only.
- Defining Pocket ID's groups and clients in the configuration gets its own brief, because it isn't needed for the upgrades.
- Pocket ID's cache stays off the data volume, because it needs no backup.
- Traefik keeps its default TLS settings although 3.8 logs a post-quantum warning about them, because the settings that silence it refuse older clients.
- Between the new layout and encryption in the stack, because the layout changes the same service files and encryption changes none of them. `feat/encryption` stays on top, so it still holds everything the reinstall needs.
- One PR, because the user prefers it over splitting off the shared database.

## Rejected
- One PostgreSQL for all services, because `ai` would then depend on another VM and need PostgreSQL opened between VMs. That undoes part of [the layout's split](new-layout.md).
- PostgreSQL 19, because it is a month old and has no bugfix release yet.
- PostgreSQL 17.12, although it is the newest version Synapse's own tests use, because the user prefers to take the major now.

## Open questions
- Do Synapse, MAS and LiteLLM create their tables and start on PostgreSQL 18.7? Synapse 1.167.1 tests only 14 and 17. Start each with an empty database, Synapse and MAS on the shared one.
- Does Pocket ID 3.4.0 start with our settings, an empty data folder owned by 65532 and an empty Docker volume at `/app/cache`? Start it and look for the two SQLite files.
- Does Teleport 19.0.2 accept our config and startup resources, and can an 18.10 agent join it with a static key? Try both in two local containers. If the join can't be tried locally, say so and add it to the go-live checks.

## Sketch
- **Pocket ID:** set `SMTP_ENABLED=true`, because emails are off without it. Replace `EMAIL_VERIFICATION_ENABLED`, and drop `EMAIL_LOGIN_NOTIFICATION_ENABLED` and `EMAIL_ONE_TIME_ACCESS_AS_ADMIN_ENABLED`, which are gone. Give the data folder to 65532 before the container starts. The OIDC addresses our services use didn't change. Sign-in alerts are now each person's own setting and start at **Unrecognized browser**, so the manual steps should say where to change that.
- **PostgreSQL 18:** the image keeps data in `/var/lib/postgresql/18/docker`, so mount the parent, `/var/lib/postgresql`.
- **Shared database:** perhaps a small PostgreSQL module that takes a list of databases with their password files, used by both modules. MAS's own volume then holds only its secrets. `tests/deployment/matrix.nix` expects two databases on two networks, so it changes on purpose.
- **LiteLLM:** requests without an effort now use `high` instead of `medium`, but only when a non-Claude model is called through the Messages API ([#55707](https://github.com/BerriAI/litellm/pull/55707)). Claude Code on `claude-*` and Codex on the Responses API aren't affected.
- **Everything else** is a new tag, with a new digest where there is one. The release notes list nothing else that touches our settings. If a newer patch release of the same minor version is out, take it.
- **After the go-live, check:** sign-in to Grafana, Matrix and the AI gateway, a test email from Pocket ID, `tsh ls`, a Matrix alert, and the checks in the [Matrix](../matrix.md) and [AI gateway](../ai-gateway.md) notes.

## Changes
- 2026-12-27: Part 1 built on `feat/image-upgrades`, from `feat/routed-network` at `59fabd7dcb45fcb47e2629667c85207baa19ce72`.
- 2026-12-27: Teleport stays at 19.0.2. The registry has a 19.0.3 image, but Teleport has no tag, release or changelog entry for it. No other image in the table has a newer patch release.
- 2026-12-27: Answered: Synapse 1.167.1, MAS 1.31.1 and LiteLLM 1.115.1 create their tables and start on PostgreSQL 18.7. Synapse and MAS ran on the shared one, set up by the generated scripts and settings, and neither could connect to the other's database. Tested with arm64 images in Docker on the user's Mac, as were the answers below.
- 2026-12-27: Answered: Pocket ID 3.4.0 starts with our settings and creates `pocket-id.db` and `francis.db`. It refuses a data folder owned by root. An empty Docker volume at `/app/cache` already belongs to its user.
- 2026-12-27: Answered: an 18.10.0 agent joins Teleport 19.0.2 with a static key through Traefik 3.8.3 and our routes. Teleport accepts our config, but not our startup resources on an empty cluster: it stops because the `matyas` user's built-in roles don't exist yet. 18.11.10 does the same, so the upgrade doesn't cause it. Fixed below.
- 2026-12-27: The user approved the design of the shared database: one `postgres` module, to which Synapse and MAS each add a database, created only when PostgreSQL first starts empty.
- 2026-12-27: Every suite passes, and `build-all` built Jupiter, its seven VMs and Home Manager in an x86-64 Linux container. Nothing is deployed. Not tested: sign-ins, real email, `tsh login` and the monitoring traces.
- 2026-12-27: The user decided to fix the Teleport start on an empty server here, because it blocks the reinstall. `matyas` gets our own `matyas-admin` role in place of the built-in `editor` and `auditor`. An empty 19.0.2 server starts with the final settings. The suites and `build-all` pass with this change too. See [the Teleport note](../teleport.md#startup-resources-and-built-in-roles).
