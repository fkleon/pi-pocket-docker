# Native SmolVM PoC for Pi Pocket

This PoC runs Pi Pocket, Pi Agent, and a nested `docker:dind` sidecar directly on
SmolVM—**no Docker Compose and no Iron Proxy**. Egress allowlisting, private-IP
blocking, and credential injection are handled natively by SmolVM.

## Architecture

```text
  host 127.0.0.1:8787
          │
          ▼
┌──────────────────────────────────────────┐
│ app VM                                   │
│ Pi Pocket (launches Chromium on demand)  │
│ block_private = true                     │
│ allow_hosts = [approved...]              │
│ [[network.credentials]] (host-injected)  │
└──────────────────────────────────────────┘

┌──────────────────────────────────────────┐
│ agent VM (one-shot)                      │
│ Pi CLI + docker CLI                      │
│ block_private = true                     │
│ allow_hosts = [approved...]              │
│ [[network.credentials]] (host-injected)  │
└────────────────┬─────────────────────────┘
                 │ --mount-socket /run/docker.sock (from dind VM, NOT host!)
                 ▼
┌──────────────────────────────────────────┐
│ dind VM                                  │
│ docker:dind                              │
│ disk volumes: /var/lib/docker,           │
│               /var/lib/containerd        │
│ block_private = true                     │
│ allow_hosts = [registries...]            │
└──────────────────────────────────────────┘
```

### Why this is simpler

- **No Iron Proxy, `ca-init`, or `socat`:** SmolVM’s host-side network stack
  enforces `block_private = true`, `allow_hosts`, and `[[network.credentials]]`
  per VM.
- **Automatic CA trust for Chromium and Node:** When `[[network.credentials]]`
  is configured, SmolVM automatically configures `/run/smolvm/ca-bundle.pem`
  (`SSL_CERT_FILE`, `NODE_EXTRA_CA_CERTS`, etc.) and writes Chromium’s
  `CACertificates` policy at `/etc/chromium/policies/managed/smolvm-credentials.json`.
- **Real guest ext4 storage for `dind`:** `volumes = ["/var/lib/docker", "/var/lib/containerd"]`
  creates guest-local disk volumes, avoiding the `overlay2` `invalid argument`
  error seen under SmolVM Docker Engine.
- **VMM hardening enabled:** `stack.sh` exports `SMOLVM_SECCOMP=enforce`,
  `SMOLVM_LANDLOCK=enforce`, and `SMOLVM_EGRESS_FLOOR=strict`.

## Prerequisites

- Linux host with KVM (`/dev/kvm`) and `smolvm` installed.
- `docker` available on the host **only for `stack.sh build`** (to build the
  adapted images and export `.tar` archives).
- `../proxy-secrets.json` (used by `stack.sh` on the host to populate
  `TYPESAFE_API_KEY`, `GITHUB_AUTH`, and `GOGS_AUTH` for SmolVM’s credential
  interceptor; secrets never enter the VM).

## Usage

```sh
cd /workspace/pi-pocket-docker/smolvm-native-poc

# 1. Build images and export .tar archives
./stack.sh build

# 2. Start dind and app+chromium VMs
./stack.sh up

# 3. Verify nested Docker from an ephemeral agent VM
./stack.sh dind-test

# 4. Run one-shot interactive Pi Agent (dind socket mounted if running)
./stack.sh agent

# 5. Check status / tear down VMs
./stack.sh status
./stack.sh down
```

### Go SDK comparison

`go-orchestrator/` reimplements the image build and machine lifecycle in Go.
It uses the embedded Go SDK from the local `/workspace/smol` checkout. It is
intentionally not feature-equivalent to `stack.sh`:

- The SDK cannot bridge the DIND socket into a separate agent VM. Its
  `dind-test` runs Docker inside the DIND VM instead.
- The SDK sets `block_private`, `allow_private`, and credential `set_header`.
  The Go SDK project uses those fields, but it cannot attach an interactive
  TTY or bridge the DIND socket into an agent VM. Use `stack.sh` for those
  features.
- The SDK cannot attach an interactive TTY. Use `stack.sh agent` for
  interactive Pi Agent sessions.

See [`go-orchestrator/README.md`](go-orchestrator/README.md) for setup and
commands. The Go project uses the new SDK `DiskVolumes` field, so it needs the
local SDK feature branch until that change is released.

### Rootful Podman alternative (drop-in for `dind`)

To run rootful Podman inside the sidecar VM instead of `docker:dind`, set `CONTAINER_RUNTIME=podman`:

```sh
CONTAINER_RUNTIME=podman ./stack.sh build
CONTAINER_RUNTIME=podman ./stack.sh up
CONTAINER_RUNTIME=podman ./stack.sh dind-test
```

`podman.smolfile` keeps the exact same boundary (`docker_socket = true`, guest ext4 `volumes = ["/var/lib/containers"]`, `block_private = true`, `allow_hosts = [...]`), serving `podman system service --time=0 unix:///var/run/docker.sock`. Both `docker` (`DOCKER_HOST=unix:///run/docker.sock`) and `podman --remote` (`CONTAINER_HOST=unix:///run/docker.sock`) can talk to the mounted socket.

Open `http://127.0.0.1:8787` on the host for Pi Pocket (check
`smolvm machine logs --name pi-native-app` for the owner sign-in link).

## Caveats

- **Path-based rules dropped:** SmolVM `[[network.credentials]]` scopes by
  hostname (`allowed_hosts`) and HTTP method, not URL path prefixes.
- **LAN Git host (`git.home.leonhardt.co.nz`):** `block_private = true` blocks
  private/LAN IPs. If `git.home.leonhardt.co.nz` resolves to a LAN address, add
  `allow_private = ["<cidr>"]` under `[network]` in `app.smolfile` and
  `agent.smolfile`.
- **Not yet executed live:** created from `/workspace/smolvm-source` (`143b632`)
  and `pi-pocket-docker` specs; validate on your Linux KVM host.

## Origins and History

### Origin
`pi-pocket-docker` started as a Docker/Podman Compose stack using `macvlan`
(`internal: true`) and `iron-proxy` for host isolation and egress filtering.
Testing `smolvm engine` (`../smolvm-poc/`) revealed several mismatches between
Compose semantics and SmolVM's VM-per-container runtime:
- `macvlan` is unsupported; `bridge` + `internal: true` blocks direct IP egress
  but still forwards unknown external DNS names upstream.
- `gateway` failed to bind port 53 because Compose `sysctls` (`ip_unprivileged_port_start`)
  are not applied.
- `dind` failed with `overlayfs ... invalid argument` because Engine named
  volumes are host-backed shares rather than guest ext4 `disk_volumes`.
- `pi-workspace` `local` volume `driver_opts` binds are not implemented.
- Socket-activated `smolvm engine` does not default to `SMOLVM_SECCOMP=enforce`,
  `SMOLVM_LANDLOCK=enforce`, or `SMOLVM_EGRESS_FLOOR=strict`.

Moving to native SmolVM (`Smolfile`s + `stack.sh`) resolves the `dind` storage
issue with guest ext4 `volumes`, enables `block_private = true` and strict
confinement flags directly, and avoids Compose translation gaps.

### Iteration History
1. **Iron Proxy over Unix-socket bridges:** `gateway` VM ran `iron-proxy` +
   `socat` (`--expose-socket`); `app` (with pre-launched `chromium` + `certutil`
   NSSDB) and `agent` ran with `net = false` and `--mount-socket` + `socat`;
   `dind` ran natively with guest ext4 disk volumes and `docker_socket = true`.
2. **On-demand Chromium + `CACertificates` policy:** dropped background
   `chromium` and `libnss3-tools`/`certutil` by letting Pi Pocket launch
   `chromium` on demand and bind-mounting `/etc/chromium/policies/managed/iron-proxy.json`.
3. **Pure native SmolVM (current):** removed `gateway` (`iron-proxy`), `ca-init`,
   `socat`, and path-based match rules; moved `app` and `agent` to native
   `block_private = true`, `allow_hosts`, and `[[network.credentials]]` (which
   automatically configures `/run/smolvm/ca-bundle.pem` and Chromium's
   `CACertificates` policy).
