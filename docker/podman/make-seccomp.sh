#!/bin/sh
# Build ./seccomp.json: Docker's default seccomp profile plus the syscalls that rootless Podman
# needs to create nested user namespaces and mount inside them. Requires curl and jq.
#
# clone3, setdomainname and the fsopen/fsconfig/fsmount/fspick mount API are not added: nested
# runs, builds and bind mounts work without them (glibc falls back to clone when clone3 returns
# ENOSYS, and crun uses open_tree/move_mount/mount_setattr for its mounts).
#
# Usage: ./docker/podman/make-seccomp.sh
set -eu

# Pinned to moby/profiles seccomp/v0.3.0; override MOBY_PROFILES_REF to update.
REF="${MOBY_PROFILES_REF:-4b8214fc4971e06172938a1f1554ccff6647ee80}"
URL="https://raw.githubusercontent.com/moby/profiles/${REF}/seccomp/default.json"
OUT="$(dirname "$0")/seccomp.json"

curl -fsSL "$URL" | jq '
  .syscalls += [{
    "names": [
      "unshare",
      "setns",
      "mount",
      "umount2",
      "pivot_root",
      "chroot",
      "clone",
      "sethostname",
      "open_tree",
      "move_mount",
      "mount_setattr"
    ],
    "action": "SCMP_ACT_ALLOW"
  }]
' > "$OUT.tmp"
mv "$OUT.tmp" "$OUT"
echo "wrote $OUT (base: $URL)"
