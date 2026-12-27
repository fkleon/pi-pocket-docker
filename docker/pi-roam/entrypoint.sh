#!/bin/sh
# Start the Pi Roam server in the foreground. Pi Roam defaults to 127.0.0.1;
# the nginx ingress runs in another container, so listen on all IPv4
# interfaces and admit the configured public host name.
set -eu

: "${HOME:=/home/user}"
export HOME
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

# Pi Roam refuses group/world-writable or non-private directories. Make the
# directories on first start when a fresh named volume is empty.
mkdir -p \
  "$XDG_CONFIG_HOME/pi/server/default" \
  "$XDG_DATA_HOME/pi/pis" \
  "$XDG_STATE_HOME/pi/pis" \
  "$XDG_CACHE_HOME/pi"
mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true
chmod 700 \
  "$HOME" \
  "$XDG_CONFIG_HOME/pi" \
  "$XDG_CONFIG_HOME/pi/server" \
  "$XDG_CONFIG_HOME/pi/server/default" \
  "$XDG_DATA_HOME/pi" \
  "$XDG_DATA_HOME/pi/pis" \
  "$XDG_STATE_HOME/pi" \
  "$XDG_STATE_HOME/pi/pis" \
  "$XDG_CACHE_HOME/pi" 2>/dev/null || true
chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true

# Allow callers to run another command, for example:
#   docker compose run --rm roam pi-roam paths
if [ "$#" -gt 0 ]; then
  exec "$@"
fi

if [ -n "${PI_ROAM_PUBLIC_HOST:-}" ]; then
  exec pi-roam server --host 0.0.0.0 --port 8799 --public-host "$PI_ROAM_PUBLIC_HOST"
fi
exec pi-roam server --host 0.0.0.0 --port 8799
