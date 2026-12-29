#!/usr/bin/env bash
# Runs the generated setup and Traefik configuration against the real Pocket ID and Traefik images.
# Needs Nix and Docker, and touches no server. Everything it starts is removed at the end.
#   tests/runtime/pocket-id.sh
set -euo pipefail
cd "$(dirname "$0")/../.."

if [ "${1:-}" != inside ]; then
  run=pocket-id-test-$$
  work=$(mktemp -d)
  cleanup() {
    set +e # A resource that was never created must not stop the rest.
    docker rm -fv "$run-id" "$run-traefik"
    docker volume rm "$run-data" "$run-key"
    docker network rm "$run"
    rm -rf "$work"
  } > /dev/null 2>&1
  trap cleanup EXIT

  nix eval --json .#nixosConfigurations.jupiter.config.microvm.vms --apply '
    vms: let
      identity = vms.identity.config.config;
      setup = identity.systemd.services.pocket-id-setup;
      pocketId = identity.virtualisation.oci-containers.containers.pocket-id;
      traefik = vms.ingress.config.config.virtualisation.oci-containers.containers.traefik;
    in {
      inherit (setup) script;
      declared = builtins.readFile setup.environment.DECLARED;
      pocketId = { inherit (pocketId) image environment; };
      traefik = { inherit (traefik) image cmd; dynamic = vms.ingress.config.config.deployment.traefik.dynamicConfig; };
    }' > "$work/config.json"
  jq -r .script "$work/config.json" > "$work/setup.sh"
  jq -r .declared "$work/config.json" > "$work/declared.json"
  jq .traefik.dynamic "$work/config.json" > "$work/dynamic.yaml" # JSON is valid YAML.

  # No telemetry, and no certificates from Let's Encrypt: Traefik then uses its own.
  jq -r '.pocketId.environment | to_entries[] | select(.key | startswith("OTEL_") | not) | "\(.key)=\(.value)"' "$work/config.json" > "$work/env"
  printf 'ENCRYPTION_KEY=%s\nSMTP_PASSWORD=unused\n' "$(openssl rand -base64 32)" >> "$work/env"
  flags=()
  while read -r flag; do flags+=("$flag"); done < <(jq -r '.traefik.cmd[] | select(test("certresolver|certificatesresolvers|tracing") | not)' "$work/config.json")

  mkdir "$work/credentials"
  for name in pocket-id-api-key $(jq -r '.clients[].secret' "$work/declared.json"); do
    printf '%s' "$(openssl rand -hex 32)" > "$work/credentials/$name"
  done

  docker build -q -t pocket-id-test-tools - > /dev/null <<< $'FROM alpine:3.23\nRUN apk add --no-cache bash curl jq'
  docker network create --internal "$run" > /dev/null
  docker run --rm -v "$run-key:/key" -v "$run-data:/data" -v "$work/credentials:/in:ro" pocket-id-test-tools \
    sh -c 'install -m 0400 -o 65532 -g 65532 /in/pocket-id-api-key /key/api-key; chown 65532:65532 /data'
  docker run -d --name "$run-id" --network "$run" --network-alias identity.jupiter.internal.cimbulka.net \
    --env-file "$work/env" -v "$run-data:/app/data" -v "$run-key:/run/pocket-id:ro" "$(jq -r .pocketId.image "$work/config.json")" > /dev/null
  docker run -d --name "$run-traefik" --network "$run" --network-alias traefik \
    -v "$work/dynamic.yaml:/etc/traefik/dynamic.yaml:ro" "$(jq -r .traefik.image "$work/config.json")" "${flags[@]}" > /dev/null

  status=0
  docker run --rm --user "$(id -u):$(id -g)" --network "container:$run-id" -v "$work:/work" -v "$PWD/tests/runtime/pocket-id.sh:/tests/runtime/pocket-id.sh:ro" \
    pocket-id-test-tools bash /tests/runtime/pocket-id.sh inside || status=1

  docker logs "$run-id" > "$work/pocket-id.log" 2>&1
  for file in "$work"/credentials/* "$work"/outdated/*; do
    if grep -qF "$(cat "$file")" "$work/pocket-id.log" "$work/setup.log"; then echo "FAIL the logs contain $(basename "$file")"; status=1; fi
  done
  link=$(docker exec "$run-id" /app/pocket-id one-time-access-token matyas 2> /dev/null | grep -o 'https://.*/lc/.*') || link=
  if [ -n "$link" ]; then echo "ok   the sign-in link command works"; else echo "FAIL no sign-in link for matyas"; status=1; fi
  if [ $status = 0 ]; then echo "All checks passed."; else echo "Some checks failed."; tail -5 "$work/setup.log"; fi
  exit $status
fi

# From here on, inside a container that shares Pocket ID's network.
export CREDENTIALS_DIRECTORY=/work/credentials DECLARED=/work/declared.json
failed=0
check() { # DESCRIPTION COMMAND...
  if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; failed=1; fi
}
setup() { bash /work/setup.sh >> /work/setup.log 2>&1; }
api() { curl -sS --fail-with-body -X "$1" -H @/tmp/key ${3+--json "$3"} "http://localhost:1411/api/admin$2"; }
is() { [ "$1" = "$2" ] || { echo "     expected: $2"; echo "     actual:   $1"; return 1; }; }

printf 'X-API-Key: %s\n' "$(cat "$CREDENTIALS_DIRECTORY/pocket-id-api-key")" > /tmp/key
declare -A client=()
while read -r id secret; do client[$secret]=$id; done < <(jq -r '.clients[] | "\(.settings.id) \(.secret)"' "$DECLARED")
matyas=$(jq -r '.users[0].settings.id' "$DECLARED")

# The state without what differs on every run.
state() {
  local id
  api GET /users | jq -S '.data | map({id, username, email, emailVerified, isAdmin, disabled, groups: ([.userGroups[].name] | sort)}) | sort_by(.id)'
  api GET /user-groups | jq -S '.data | map({name, friendlyName}) | sort_by(.name)'
  for id in $(api GET /clients | jq -r '.data | sort_by(.id)[].id'); do
    api GET "/clients/$id" | jq -S '{id, name, callbackURLs, pkceEnabled, isPublic, deviceCodeEnabled, isGroupRestricted, groups: ([.allowedUserGroups[].name] | sort), secrets: (.credentials.secrets | length)}'
  done
}
# An accepted secret gets past the client check and fails on the made-up code instead.
answer() { # CLIENT_ID SECRET_FILE
  curl -sS -K <(printf 'user = "%s:%s"' "$1" "$(cat "$2")") -d grant_type=authorization_code -d code=made-up -d redirect_uri=https://example.invalid \
    -d code_verifier=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa http://localhost:1411/api/oidc/token | jq -r .error
}
secrets_work() {
  local name
  for name in "${!client[@]}"; do is "$(answer "${client[$name]}" "$CREDENTIALS_DIRECTORY/$name")" invalid_grant || return 1; done
}

echo "== Setup"
curl -sS --fail --retry 60 --retry-delay 1 --retry-all-errors -o /dev/null http://localhost:1411/healthz 2> /dev/null

api POST /users '{"id":"11111111-1111-4111-8111-111111111111","username":"Matyas","email":"other@example.invalid"}' > /dev/null
other_id_fails() { ! setup && grep -q "already has a user 'matyas', with ID 11111111-1111-4111-8111-111111111111" /work/setup.log; }
check "a matyas with another ID makes the setup fail with a clear message" other_id_fails
check "Pocket ID keeps running after that" curl -sS --fail -o /dev/null http://localhost:1411/healthz
api DELETE /users/11111111-1111-4111-8111-111111111111

check "the setup works on an empty database" setup
state > /tmp/first
wanted=$(jq -S '[.clients[] | {id: .settings.id, groups: (.groups | sort), restricted: .settings.isGroupRestricted}] | sort_by(.id)' "$DECLARED")
as_declared() {
  is "$(api GET /clients | jq -S '[.data[] | {id, groups: ([.allowedUserGroups[].name] | sort), restricted: .isGroupRestricted}] | sort_by(.id)')" "$wanted" &&
    is "$(api GET /user-groups | jq -c '[.data[].name] | sort')" "$(jq -c '[.groups[].name] | sort' "$DECLARED")" &&
    is "$(api GET "/users/$matyas" | jq -c '[.username, .isAdmin, ([.userGroups[].name] | sort)]')" "$(jq -c '.users[0] | [.settings.username, true, (.groups | sort)]' "$DECLARED")"
}
check "apps, groups and matyas are as declared" as_declared
check "each app's secret works" secrets_work
is_repeatable() { setup && state > /tmp/second && diff /tmp/first /tmp/second; }
check "a second run changes nothing" is_repeatable

echo "== Changes made by hand"
editor=$(api GET /user-groups | jq -r '.data[] | select(.name == "grafana-editor").id')
stray=$(api POST /user-groups '{"name":"stray","friendlyName":"Stray"}' | jq -r .id)
api POST /users "{\"id\":\"22222222-2222-4222-8222-222222222222\",\"username\":\"guest\",\"email\":\"guest@example.invalid\",\"userGroupIds\":[\"$editor\",\"$stray\"]}" > /dev/null
api POST /clients '{"id":"stray/app+1","name":"Stray"}' > /dev/null
for i in $(seq 120); do api POST /user-groups "{\"name\":\"bulk-$i\",\"friendlyName\":\"Bulk $i\"}" > /dev/null; done # More than one page.
grafana=${client[grafana-oidc-client-secret]}
api PATCH "/clients/$grafana" '{"isGroupRestricted":false,"pkceEnabled":false,"callbackURLs":["https://evil.example"]}' > /dev/null
api PUT "/users/$matyas/user-groups" '{"userGroupIds":[]}' > /dev/null
api PATCH "/users/$matyas" '{"isAdmin":false,"disabled":true}' > /dev/null
for _ in $(seq 19); do api POST "/clients/$grafana/secrets" > /dev/null; done
check "the setup repairs them, also at the limit of 20 secrets" setup
check "undeclared apps and groups are gone, the rest is as declared" as_declared
guest_survives() {
  is "$(api GET /users/22222222-2222-4222-8222-222222222222 | jq -c '[.username, [.userGroups[].name]]')" '["guest",["grafana-editor"]]'
}
check "an undeclared person keeps their account and declared group" guest_survives
api DELETE /users/22222222-2222-4222-8222-222222222222
state > /tmp/third
check "the state equals the first run's" diff /tmp/first /tmp/third

echo "== Database older than the secrets"
mkdir /work/outdated
for name in "${!client[@]}"; do
  cp "$CREDENTIALS_DIRECTORY/$name" /work/outdated/
  head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$CREDENTIALS_DIRECTORY/$name"
done
check "the setup replaces the secrets" setup
check "the new secrets work" secrets_work
old_refused() { local name; for name in "${!client[@]}"; do is "$(answer "${client[$name]}" "/work/outdated/$name")" invalid_client || return 1; done; }
check "the old secrets don't" old_refused
state > /tmp/fourth
check "each app still has one secret" diff /tmp/first /tmp/fourth
# Every answer during a run must accept the secret.
no_gap() {
  local name=grafana-oidc-client-secret pid count=0
  setup & pid=$!
  while kill -0 $pid 2> /dev/null; do
    is "$(answer "$grafana" "$CREDENTIALS_DIRECTORY/$name")" invalid_grant || return 1
    count=$((count + 1))
    sleep 0.05 # Pocket ID allows 100 requests per second.
  done
  wait $pid && [ $count -gt 3 ]
}
sleep 3 # Lets Pocket ID's rate limit recover.
check "a secret works during the whole run" no_gap

echo "== Routes"
status_of() { # PORT HOST PATH
  curl -sk --path-as-is -o /tmp/body -w '%{http_code}' -H @/tmp/key --connect-to "::traefik:$1" "https://$2$3"
}
curl -sk --retry 30 --retry-delay 1 --retry-all-errors -o /dev/null https://traefik:443/
private=443 public=8443
# Only Pocket ID runs here, so a route to another app answers with an error of its own, and a missing route with 404.
routed() { # PORT HOST PATH
  [ "$(status_of "$@")" != 404 ] || ! grep -q '^404 page not found' /tmp/body || { echo "     $2$3 has no route on $1"; return 1; }
}
unrouted() { ! routed "$@" > /dev/null; }
not_admin() { status_of $public id.cimbulka.net "$1" > /dev/null; ! grep -q '"username"' /tmp/body; }
for port in $private $public; do
  check "Pocket ID answers on $port" is "$(status_of $port id.cimbulka.net /.well-known/openid-configuration)" 200
  for target in teleport.cimbulka.net/ grafana.cimbulka.net/ element.cimbulka.net/ mas.cimbulka.net/ cimbulka.net/.well-known/matrix/client \
    matrix.cimbulka.net/_matrix/client/versions matrix.cimbulka.net/_matrix/client/v3/login; do
    check "$target is routed on $port" routed $port "${target%%/*}" "/${target#*/}"
  done
done
check "the admin API answers on $private" is "$(status_of $private id.cimbulka.net /api/admin/users)" 200
check "the AI gateway is routed on $private" routed $private ai.cimbulka.net /
for path in / /ui /sso/callback /v1/models; do check "ai.cimbulka.net$path is not public" unrouted $public ai.cimbulka.net "$path"; done
check "first-admin sign-up is not public" unrouted $public id.cimbulka.net /api/signup/setup
check "sign-up by invitation stays public" routed $public id.cimbulka.net /api/signup
for path in /api/admin /api/admin/users //api/admin/users /api//admin/users /api/./admin/users /x/../api/admin/users /api/%61dmin/users /api%2Fadmin/users \
  /api%2fadmin%2fusers /%2Fapi/admin/users /api/%2Fadmin/users /x/..%2Fapi/admin/users /api/%252Fadmin/users /api%5Cadmin/users /api/Admin/users; do
  check "$path doesn't reach the admin API from the internet" not_admin "$path"
done
exit $failed
