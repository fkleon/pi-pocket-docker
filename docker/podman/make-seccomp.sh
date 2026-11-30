#!/bin/sh
# Build ./seccomp.json: Docker's default seccomp profile plus the syscalls that rootless Podman
# needs to create nested user namespaces and mount inside them. Requires curl and jq.
#
# Usage: ./docker/podman/make-seccomp.sh && echo 'PODMAN_SECCOMP=./docker/podman/seccomp.json' >> .env
set -eu

# Pin to the moby/profiles commit or tag matching your Docker Engine if desired.
REF="${MOBY_PROFILES_REF:-main}"
URL="https://raw.githubusercontent.com/moby/profiles/${REF}/seccomp/default.json"
OUT="$(dirname "$0")/seccomp.json"

curl -fsSL "$URL" | jq '
  .syscalls += [{
    "names": ["unshare", "setns", "mount", "umount2", "pivot_root", "clone"],
    "action": "SCMP_ACT_ALLOW"
  }]
' > "$OUT.tmp"
mv "$OUT.tmp" "$OUT"
echo "wrote $OUT (base: $URL)"
