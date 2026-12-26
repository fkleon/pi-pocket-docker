#!/bin/sh
# Against a running, freshly initialized stack. COMPOSE_ENGINE may be docker
# (default) or podman; the selected engine's Compose provider is used.
set -eu
engine=${COMPOSE_ENGINE:-docker}
file=${COMPOSE_FILE:-docker-compose.yml}
compose() { "$engine" compose -f "$file" "$@"; }
check_nonroot='test "$(id -u)" -ne 0 &&
  test "$(awk "/^CapEff:/ {print \$2}" /proc/self/status | tr -d 0)" = ""'
check_user="$check_nonroot"' && test "$HOME" = /home/user &&
  grep -q "^user:.*:/home/user:" /etc/passwd'
for service in gateway ingress; do
  compose exec -T "$service" sh -eu -c "$check_nonroot"
done
for service in chrome app; do
  compose exec -T "$service" sh -eu -c "$check_user"
done
compose --profile agent run --rm --no-deps --entrypoint /bin/sh agent -eu -c "$check_user"
compose run --rm --no-deps --entrypoint /bin/sh ca-init -eu -c "$check_user"

app_uid=$(compose exec -T app id -u | tr -d '\r\n')
app_gid=$(compose exec -T app id -g | tr -d '\r\n')
agent_uid=$(compose --profile agent run --rm --no-deps --entrypoint id agent -u | tr -d '\r\n')
agent_gid=$(compose --profile agent run --rm --no-deps --entrypoint id agent -g | tr -d '\r\n')
[ "$app_uid:$app_gid" = "$agent_uid:$agent_gid" ]
chrome_uid=$(compose exec -T chrome id -u | tr -d '\r\n')
chrome_gid=$(compose exec -T chrome id -g | tr -d '\r\n')
[ "$app_uid:$app_gid" = "$chrome_uid:$chrome_gid" ]
gateway_uid=$(compose exec -T gateway id -u | tr -d '\r\n')
ca_uid=$(compose run --rm --no-deps --entrypoint id ca-init -u | tr -d '\r\n')
[ "$gateway_uid" = "$ca_uid" ]
[ "$gateway_uid" != "$app_uid" ]
compose exec -T gateway sh -eu -c 'test -r /run/iron-proxy/ca.key; test -n "${TYPESAFE_API_KEY:-}"'
compose exec -T app sh -eu -c 'test ! -e /run/iron-proxy/ca.key; test -z "${TYPESAFE_API_KEY:-}"'
compose exec -T chrome sh -eu -c 'test ! -e /run/iron-proxy/ca.key; test -z "${TYPESAFE_API_KEY:-}"; test -w "$HOME/.local/share/pki/nssdb"'

# Test Pi Roam identity and isolation when the roam profile is running.
if [ -n "$(compose --profile roam ps -q roam 2>/dev/null || true)" ]; then
  compose exec -T roam sh -eu -c "$check_user"
  roam_uid=$(compose exec -T roam id -u | tr -d '\r\n')
  roam_gid=$(compose exec -T roam id -g | tr -d '\r\n')
  [ "$app_uid:$app_gid" = "$roam_uid:$roam_gid" ]
  compose exec -T roam sh -eu -c 'test ! -e /run/iron-proxy/ca.key; test -w /workspace; test -w "$HOME/.local/share/pi"'
fi

# Test shared workspace access and chrome read-only mount enforcement.
name=.identity-test-$$
trap 'compose exec -T app rm -rf "/workspace/$name" >/dev/null 2>&1 || :' EXIT HUP INT TERM
compose exec -T app sh -eu -c 'mkdir "$1"; echo workspace-test > "$1/file"' sh "/workspace/$name"
compose exec -T chrome sh -eu -c 'test -r "$1/file"; test ! -w "$1/file"' sh "/workspace/$name"
compose --profile agent run --rm --no-deps --entrypoint /bin/sh agent -eu -c 'test -w "$1/file"' sh "/workspace/$name"
if [ -n "$(compose --profile roam ps -q roam 2>/dev/null || true)" ]; then
  compose exec -T roam sh -eu -c 'test -r "$1/file"; test -w "$1/file"' sh "/workspace/$name"
fi
echo 'Container identity and shared-volume tests passed.'
