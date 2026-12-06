#!/usr/bin/env bash
set -euo pipefail

# Native SmolVM stack orchestrator for Pi Pocket (without Iron Proxy).
# Uses SmolVM's native egress allowlisting, block_private, and credential binding.

POC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$POC_DIR/.." && pwd)"
STATE_DIR="${SMOLVM_NATIVE_STATE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/pi-pocket-smolvm}"
IMG_DIR="$STATE_DIR/images"

# Enforce VMM seccomp, Landlock, and strict egress floor on Linux hosts.
export SMOLVM_SECCOMP="${SMOLVM_SECCOMP:-enforce}"
export SMOLVM_LANDLOCK="${SMOLVM_LANDLOCK:-enforce}"
export SMOLVM_EGRESS_FLOOR="${SMOLVM_EGRESS_FLOOR:-strict}"

PREFIX="${SMOLVM_STACK_PREFIX:-pi-native}"
CONTAINER_RUNTIME="${CONTAINER_RUNTIME:-dind}" # dind | podman
APP_VM="${PREFIX}-app"
DIND_VM="${PREFIX}-${CONTAINER_RUNTIME}"

source_env() {
  if [[ -f "$ROOT_DIR/.env" ]]; then
    set -a
    # shellcheck disable=SC1091
    source "$ROOT_DIR/.env"
    set +a
  fi
}

# Read credential values from ../proxy-secrets.json into host env vars for
# SmolVM's credential interceptor (values stay on the host, never in the VM).
load_host_credentials() {
  source .env
  return
  local secrets_file="$ROOT_DIR/proxy-secrets.json"
  [[ -f "$secrets_file" ]] || return 0
  eval "$(
    node -e '
      const fs = require("node:fs");
      const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      const sh = (k, v) => v ? `export ${k}=${JSON.stringify(v)}` : "";
      const out = [];
      if (!process.env.TYPESAFE_API_KEY && s.TYPESAFE_API_KEY)
        out.push(sh("TYPESAFE_API_KEY", s.TYPESAFE_API_KEY));
      if (!process.env.GITHUB_AUTH && s.GITHUB_RO_KEY)
        out.push(sh("GITHUB_AUTH", "Basic " + Buffer.from("x-access-token:" + s.GITHUB_RO_KEY).toString("base64")));
      if (!process.env.GOGS_AUTH && s.GOGS_RW_KEY)
        out.push(sh("GOGS_AUTH", "Basic " + Buffer.from("pi-agent:" + s.GOGS_RW_KEY).toString("base64")));
      console.log(out.join("\n"));
    ' "$secrets_file"
  )"
}

prepare_dirs() {
  mkdir -p \
    "$IMG_DIR" \
    "$STATE_DIR/pi-home" \
    "$STATE_DIR/pi-data" \
    "$STATE_DIR/pi-pocket-data"
}

build_images() {
  source_env
  prepare_dirs

  local pocket_ver="${PI_POCKET_VERSION:-0.31.2}"
  local agent_ver="${PI_AGENT_VERSION:-1.7.0}"
  local agent_sum="${PI_AGENT_CHECKSUM:-sha256:42f7ed67e83f727fe51dd2746d50dc45c7d1784159a9518296a282402ac68f4a}"

  echo "==> Building base Pi Pocket & Pi Agent images..."
  docker build -t "local/pi-pocket:${pocket_ver}" -f "$ROOT_DIR/docker/app.Dockerfile" "$ROOT_DIR"
  docker build -t "local/pi-agent:${agent_ver}" \
    --build-arg "VERSION=${agent_ver}" \
    --build-arg "CHECKSUM=${agent_sum}" \
    -f "$ROOT_DIR/docker/agent.Dockerfile" "$ROOT_DIR/docker"

  echo "==> Building SmolVM-adapted images (chromium / docker-cli + podman)..."
  docker build -t local/pi-native-app:latest --build-arg "PI_POCKET_VERSION=${pocket_ver}" -f "$POC_DIR/app.Dockerfile" "$POC_DIR"
  docker build -t local/pi-native-agent:latest --build-arg "PI_AGENT_VERSION=${agent_ver}" -f "$POC_DIR/agent.Dockerfile" "$POC_DIR"
  if [[ "$CONTAINER_RUNTIME" == "podman" ]]; then
    docker build -t local/pi-native-podman:latest -f "$POC_DIR/podman.Dockerfile" "$POC_DIR"
  fi

  echo "==> Exporting OCI archives for smolvm..."
  docker save local/pi-native-app:latest -o "$IMG_DIR/app.tar"
  docker save local/pi-native-agent:latest -o "$IMG_DIR/agent.tar"
  if [[ "$CONTAINER_RUNTIME" == "podman" ]]; then
    docker save local/pi-native-podman:latest -o "$IMG_DIR/podman.tar"
  fi
}

vm_exists() {
  smolvm machine status --name "$1" >/dev/null 2>&1
}

dind_sock_path() {
  local dir
  dir="$(smolvm machine data-dir --name "$DIND_VM")"
  echo "$dir/docker.sock"
}

cmd_up() {
  prepare_dirs
  load_host_credentials
  if [[ ! -f "$IMG_DIR/app.tar" ]]; then
    echo "Missing $IMG_DIR/app.tar. Run: $0 build" >&2
    exit 1
  fi

  if ! vm_exists "$DIND_VM"; then
    if [[ "$CONTAINER_RUNTIME" == "podman" ]]; then
      [[ -f "$IMG_DIR/podman.tar" ]] || { echo "Missing $IMG_DIR/podman.tar. Run: CONTAINER_RUNTIME=podman $0 build" >&2; exit 1; }
      smolvm machine create --name "$DIND_VM" -s "$POC_DIR/podman.smolfile" --image "$IMG_DIR/podman.tar"
    else
      smolvm machine create --name "$DIND_VM" -s "$POC_DIR/dind.smolfile"
    fi
  fi
  smolvm machine start --name "$DIND_VM"

  local dind_sock
  dind_sock="$(dind_sock_path)"
  echo "==> Waiting for nested dind socket ($dind_sock)..."
  for _ in $(seq 1 30); do
    [[ -S "$dind_sock" ]] && break
    sleep 1
  done

  if ! vm_exists "$APP_VM"; then
    smolvm machine create --name "$APP_VM" \
      -s "$POC_DIR/app.smolfile" \
      --image "$IMG_DIR/app.tar" \
      -v "$STATE_DIR/pi-home:/home/user" \
      -v "$STATE_DIR/pi-data:/home/user/.pi" \
      -v "$STATE_DIR/pi-pocket-data:/home/user/.pi-pocket" \
      -v "${PI_WORKSPACE_DIR:-$ROOT_DIR/workspace}:/workspace"
  fi
  smolvm machine start --name "$APP_VM"

  echo ""
  echo "Native SmolVM stack started:"
  echo "  Pi Pocket UI: http://127.0.0.1:8787"
  echo "  DIND socket:  $dind_sock"
}

cmd_agent() {
  prepare_dirs
  load_host_credentials
  if [[ ! -f "$IMG_DIR/agent.tar" ]]; then
    echo "Missing $IMG_DIR/agent.tar. Run: $0 build" >&2
    exit 1
  fi

  local dind_sock
  dind_sock="$(dind_sock_path)"
  local extra_sock=()
  if [[ -S "$dind_sock" ]]; then
    extra_sock=(--mount-socket "$dind_sock:/run/docker.sock")
  fi

  smolvm machine run -it \
    -s "$POC_DIR/agent.smolfile" \
    --image "$IMG_DIR/agent.tar" \
    -v "$STATE_DIR/pi-home:/home/user" \
    -v "$STATE_DIR/pi-data:/home/user/.pi" \
    -v "${PI_WORKSPACE_DIR:-$ROOT_DIR/workspace}:/workspace" \
    "${extra_sock[@]}" \
    -- "$@"
}

cmd_dind_test() {
  prepare_dirs
  load_host_credentials
  if [[ ! -f "$IMG_DIR/agent.tar" ]]; then
    echo "Missing $IMG_DIR/agent.tar. Run: $0 build" >&2
    exit 1
  fi
  local dind_sock
  dind_sock="$(dind_sock_path)"
  [[ -S "$dind_sock" ]] || { echo "DIND socket not found at $dind_sock. Run: $0 up" >&2; exit 1; }

  local test_cmd='docker info && docker run --rm alpine:latest echo nested-docker-ok'
  if [[ "$CONTAINER_RUNTIME" == "podman" ]]; then
    test_cmd='podman --remote info && podman --remote run --rm docker.io/library/alpine:latest echo nested-podman-ok'
  fi

  smolvm machine run \
    -s "$POC_DIR/agent.smolfile" \
    --image "$IMG_DIR/agent.tar" \
    --mount-socket "$dind_sock:/run/docker.sock" \
    -- /bin/sh -c "$test_cmd"
}

cmd_down() {
  for vm in "$APP_VM" "$DIND_VM"; do
    smolvm machine stop --name "$vm" >/dev/null 2>&1 || true
    smolvm machine delete --name "$vm" --force >/dev/null 2>&1 || true
  done
}

cmd_status() {
  for vm in "$APP_VM" "$DIND_VM"; do
    echo "=== $vm ==="
    smolvm machine status --name "$vm" 2>&1 || true
  done
}

case "${1:-}" in
  build)     build_images ;;
  up)        cmd_up ;;
  agent)     shift; cmd_agent "$@" ;;
  dind-test) cmd_dind_test ;;
  status)    cmd_status ;;
  down)      cmd_down ;;
  *)
    echo "Usage: $0 {build|up|agent [args...]|dind-test|status|down}" >&2
    exit 1
    ;;
esac
