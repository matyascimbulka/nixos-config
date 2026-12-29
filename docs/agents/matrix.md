# Matrix

Last checked: 2026-12-27

Synapse, the Matrix Authentication Service (MAS), Hookshot and Element Web run on the `matrix` VM.
The move from Synapse's own login to MAS is finished.

- `cimbulka.net` is the Matrix ID domain and can't change once the homeserver is in use.
  The homeserver is `https://matrix.cimbulka.net` and MAS is `https://mas.cimbulka.net`.
- Pocket ID is the only way to sign in. Password login and federation are off.
- `mas.providerId` in `modules/microvms/matrix.nix` is the last part of the callback URL
  registered in Pocket ID. Changing it breaks sign-in until the client is updated.
- MAS takes the Matrix username from Pocket ID's `preferred_username`. Hookshot's operator
  is `@matyas:cimbulka.net`.
- Synapse and MAS share one PostgreSQL 18 (`modules/containers/postgres.nix`) in
  `/var/lib/matrix-postgres`. Each has its own database, user and password there, and can't connect
  to the other's database. MAS's own volume, `/var/lib/matrix-authentication`, holds only its keys.
- **User decision (2026-12-27):** one PostgreSQL for both, to have fewer database servers. Its
  databases are created only when it first starts empty. Adding one to
  `deployment.postgres.databases` later stops all of Matrix, because `postgres-credentials` finds no
  password for it and fails. Change the module to create databases on every start first.
- If that first start is interrupted, PostgreSQL runs without the databases and Synapse and MAS keep
  failing with `password authentication failed`. As long as nothing has been stored, stop
  `docker-postgres`, delete `/var/lib/matrix-postgres/data` and restart the VM.
- The services create their passwords and keys on first start. Next to existing databases,
  `postgres-credentials` and `mas-state` refuse to create a missing one again and ask for a backup
  instead. PostgreSQL waits for both, because MAS's keys have to exist before the databases do.

Checks from a tailnet client (untested). Both commands should print `https://mas.cimbulka.net/`, with
or without the last slash:

```sh
curl -fsS https://matrix.cimbulka.net/_matrix/client/v1/auth_metadata | jq -r .issuer
curl -fsS https://mas.cimbulka.net/.well-known/openid-configuration | jq -r .issuer
```

If they don't, read `docker-mas`, `docker-postgres`, `docker-synapse`, `postgres-credentials` and
`mas-state` in the `matrix` VM's journal, and don't delete state while debugging. Then sign in with Element Web and
Element X and check that both show the same account. Test QR sign-in and notifications on a
locked phone separately. QR sign-in doesn't verify the device for encryption.

Upstream: [Configure Synapse for MAS](https://element-hq.github.io/matrix-authentication-service/setup/homeserver.html).
