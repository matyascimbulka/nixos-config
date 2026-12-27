# Pocket ID

Last checked: 2026-12-27

Pocket ID on the `identity` VM signs people in to Grafana, Matrix and the AI gateway.
`pocket-id-setup` applies the groups, people and apps in `modules/microvms/identity.nix` each time
the VM starts.

- **User decision (2026-12-27):** the configuration owns all groups and apps and deletes any it
  doesn't declare. Changes made on the website last until `identity` restarts.
- People are different, because deleting one deletes their passkeys. The setup never deletes a
  person, and it changes only declared people. `matyas` is the only one, because the AI gateway's
  `adminSubject` needs a fixed ID.
- **User decision (2026-12-27):** the internet can't reach the admin API, because the setup's API
  key has every admin right and never expires, or the page that creates the first admin. Inviting
  people doesn't need that page. Pocket ID reads `%2f` in a path as a slash, so its public route
  refuses every path that has one.
- Jupiter creates the API key and the apps' secrets once, in `/var/lib/pocket-id-secrets`. To
  replace one, delete its file, restart `pocket-id-secrets` on Jupiter, then restart `identity` and
  the app's VM (untested). People can't sign in to the app between those two restarts.
- Pocket ID can't tell which stored secret is the declared one, but accepts the same one twice. So
  the setup adds it again and then deletes the others. An app that already has the declared secret
  keeps working the whole time.
- All three apps use PKCE, so the setup requires it. An app without PKCE can't sign in.
- Each address can use five login codes at once, then one every ten seconds. More get a 429, which
  looks like a failed sign-in. Everyone who comes through the Cloudflare tunnel probably shares
  these limits and one address in the audit log, because nothing makes Traefik trust the address
  that `cloudflared` passes on. This comes from reading the configuration and isn't tested.
- If the setup fails, Pocket ID keeps running with what it had. Read
  `journalctl -u pocket-id-setup` on `identity`.

After a change, run `tests/runtime/pocket-id.sh`, described in the
[testing guide](../../tests/README.md#runtime-tests).
