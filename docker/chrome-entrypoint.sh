#!/bin/sh
set -eu

db=$HOME/.local/share/pki/nssdb
mkdir -p "$db"
if [ ! -e "$db/cert9.db" ]; then
  certutil -d "sql:$db" -N --empty-password
fi
if certutil -d "sql:$db" -L -n iron-proxy >/dev/null 2>&1; then
  certutil -d "sql:$db" -D -n iron-proxy
fi
certutil -d "sql:$db" -A -t 'C,,' -n iron-proxy -i /etc/ssl/certs/iron-proxy.pem
mkdir -p -m 700 /tmp/chrome
exec /headless-shell/run.sh "$@"
