#!/bin/sh
set -eu

sock=${PODMAN_SOCK:-/run/podman/podman.sock}
rm -f "$sock"

# `podman system service` forces mode 0600 on unix:// sockets (ignoring umask).
# Wait for it to bind the socket, then ensure APP_GID + 0660 so app/agent can connect.
(
  tries=0
  until [ -S "$sock" ] || [ "$tries" -ge 100 ]; do
    tries=$((tries + 1))
    sleep 0.1
  done
  if [ -S "$sock" ]; then
    [ -z "${SOCKET_GROUP:-}" ] || chgrp "$SOCKET_GROUP" "$sock"
    chmod 0660 "$sock"
  fi
) &

exec podman system service --time=0 "unix://$sock"
