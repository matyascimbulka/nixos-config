# Makes Pocket ID match $DECLARED. Safe to repeat. pocket-id.nix sets $api_key. It never prints a reply that could hold a secret.
set -euo pipefail
shopt -s inherit_errexit

# shortcut: no retries, because a run makes about 30 requests and Pocket ID allows 300 at once. Retry on 429 if it ever has to delete hundreds.
api() { # METHOD PATH, with a JSON body on stdin unless it is GET or DELETE. Prints the reply.
  local reply body=(--json @-)
  case $1 in GET | DELETE) body=() ;; esac
  if ! reply=$(curl -sS --max-time 30 --fail-with-body -X "$1" "${body[@]}" -H @<(printf 'X-API-Key: %s\n' "$api_key") \
    "http://localhost:1411/api/admin$2"); then
    echo "$1 $2 failed: $reply" >&2
    return 1
  fi
  printf '%s\n' "$reply"
}

list() { # PATH. Prints every item of a paginated collection, one per line.
  local page=0 pages=1 reply
  while ((page++ < pages)); do
    reply=$(api GET "$1?pagination%5Blimit%5D=100&pagination%5Bpage%5D=$page")
    jq -c '.data[]' <<< "$reply"
    pages=$(jq .pagination.totalPages <<< "$reply")
  done
}

group_ids() { # Reads an object with group names in `groups` and prints the body that assigns those groups.
  jq -c --argjson ids "$group_id_by_name" '{userGroupIds: [.groups[] | $ids[.]]}'
}

# The first start downloads the image, so this waits for up to ten minutes.
curl -sS --max-time 5 --fail --retry 600 --retry-delay 1 --retry-max-time 600 --retry-all-errors -o /dev/null http://localhost:1411/healthz 2> /dev/null ||
  { echo "Pocket ID didn't start within ten minutes." >&2; exit 1; }

# Users come first, because Pocket ID offers its first visitor an admin account until one exists.
people=$(list /users)
while read -r user; do
  username=$(jq -r .settings.username <<< "$user")
  id=$(jq -r .settings.id <<< "$user")
  existing=$(jq -r --arg name "$username" 'select((.username | ascii_downcase) == ($name | ascii_downcase)).id' <<< "$people")
  if [ -n "$existing" ] && [ "$existing" != "$id" ]; then
    echo "Pocket ID already has a user '$username', with ID $existing instead of the declared $id. Rename or delete that user, or declare its ID." >&2
    exit 1
  fi
  if jq -se --arg id "$id" 'any(.id == $id)' <<< "$people" > /dev/null; then
    jq .settings <<< "$user" | api PATCH "/users/$id" > /dev/null
  else
    jq .settings <<< "$user" | api POST /users > /dev/null
  fi
done < <(jq -c '.users[]' "$DECLARED")

# Pocket ID chooses the IDs of groups, so they are matched by name.
groups=$(list /user-groups)
undeclared=$(jq -r --slurpfile declared "$DECLARED" 'select(.name | IN($declared[0].groups[].name) | not).id' <<< "$groups")
for id in $undeclared; do
  api DELETE "/user-groups/$id"
done
while read -r group; do
  id=$(jq -r --argjson group "$group" 'select(.name == $group.name).id' <<< "$groups")
  if [ -n "$id" ]; then
    api PUT "/user-groups/$id" <<< "$group" > /dev/null
  else
    api POST /user-groups <<< "$group" > /dev/null
  fi
done < <(jq -c '.groups[]' "$DECLARED")
groups=$(list /user-groups)
group_id_by_name=$(jq -cs 'map({(.name): .id}) | add // {}' <<< "$groups")

# Set from the user's side, because setting a group's members would remove undeclared people.
while read -r user; do
  id=$(jq -r .settings.id <<< "$user")
  group_ids <<< "$user" | api PUT "/users/$id/user-groups" > /dev/null
done < <(jq -c '.users[]' "$DECLARED")

clients=$(list /clients)
# Pocket ID's own encoding for IDs in paths, because an ID may contain a slash.
undeclared=$(jq -r --slurpfile declared "$DECLARED" 'select(.id | IN($declared[0].clients[].settings.id) | not).id
  | "~" + (@base64 | gsub("="; "") | gsub("[+]"; "-") | gsub("/"; "_"))' <<< "$clients")
for id in $undeclared; do
  api DELETE "/clients/$id"
done
while read -r client; do
  id=$(jq -r .settings.id <<< "$client")
  if jq -se --arg id "$id" 'any(.id == $id)' <<< "$clients" > /dev/null; then
    jq .settings <<< "$client" | api PUT "/clients/$id" > /dev/null
  else
    jq .settings <<< "$client" | api POST /clients > /dev/null
  fi
  group_ids <<< "$client" | api PUT "/clients/$id/allowed-user-groups" > /dev/null

  # Pocket ID can't say which secret is the declared one, but it accepts the same one twice. So add
  # it again and then delete all others: it works the whole time.
  secrets=$(api GET "/clients/$id/secrets")
  if (($(jq length <<< "$secrets") >= 20)); then # Pocket ID's limit. The last one isn't ours, because ours was once the only one.
    api DELETE "/clients/$id/secrets/$(jq -r '.[-1].id' <<< "$secrets")"
  fi
  new=$(jq -Rs '{secret: .}' "$CREDENTIALS_DIRECTORY/$(jq -r .secret <<< "$client")" | api POST "/clients/$id/secrets" | jq -r .id)
  secrets=$(api GET "/clients/$id/secrets")
  outdated=$(jq -r --arg new "$new" '.[].id | select(. != $new)' <<< "$secrets")
  for secret in $outdated; do
    api DELETE "/clients/$id/secrets/$secret"
  done
done < <(jq -c '.clients[]' "$DECLARED")
